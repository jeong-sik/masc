(* Listener actions shared by the embedded station and the native HTTP
   receiver. Selection, receipt lookup and the presenter's alert use the
   same schedule, database transaction and instant. *)
module Command = Radio_store.Command
module Config = Radio_station.Config
module Database = Radio_store.Database
module Instant = Radio_store.Instant
module Json = Addon_records.Json
module Laws = Radio_web_laws
module Presenters = Radio_store.Presenters
module Reactions = Radio_store.Reactions
module Requests = Radio_store.Requests
module Schedule = Radio_station.Schedule
module Signal = Radio_store.Signal
module Signals = Radio_store.Signals
module Text = Radio_station.Text
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks
open Result.Syntax

type 'a answer = {
  status : int;
  body : Yojson.Safe.t;
  notify : 'a option;
}

type reaction = { channel : string; counts : Yojson.Safe.t; at : float }

let reject status ?reason message =
  let code = Option.to_list (Option.map (fun name -> "reason", `String name) reason) in
  { status; body = `Assoc (("error", `String message) :: code); notify = None }

let theirs result =
  Result.map_error (fun reason -> Command.Refused { code = "invalid_input"; reason }) result

type sent = (string * Yojson.Safe.t) list

let one_of (sent : sent) name = List.assoc_opt name sent

let text_of sent name =
  match one_of sent name with
  | None | Some `Null -> Ok None
  | Some (`String text) -> Ok (Some text)
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _) -> Error (name ^ " must be a text")

let channel config sent =
  let* asked = text_of sent "channel" in
  Radio_web_pages.channel config asked

let longest_words = Radio_web_discovery.longest_words
let longest_link_text = Radio_web_discovery.longest_link_text

let somebody = "Listener"
let longest_name = 40
let longest_note = 240

let one_line name ~most text = Result.map_error (fun why -> name ^ " " ^ why) (Text.plain ~most text)

let name_of sent =
  match one_of sent "listener" with
  | Some (`String name) when not (Json.is_blank name) -> one_line "listener" ~most:longest_name name
  | Some _ | None -> Ok somebody

(* Missing query and note fields are empty. JSON null is not a string. *)
let optional_text sent key =
  match one_of sent key with
  | None -> Ok ""
  | Some (`String value) -> Ok value
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) -> Error (key ^ " must be a text")

let note_of sent =
  let* note = optional_text sent "note" in
  match Text.one_line ~tabs:true note with
  | "" -> Ok ""
  | words -> one_line "note" ~most:longest_note words

let is_a_video = function
  | Track.Video _ -> true
  | Track.Apple_song _ | Track.Spotify_song _ | Track.Soundcloud_song _ | Track.Local_file _ | Track.Vault_file _ ->
    false

(* Our page can send a video along with what was typed. *)
let video_of sent =
  let+ video = text_of sent "video" in
  match Option.bind video Track.of_link with
  | Some place when is_a_video place.id -> Some place
  | Some _ | None -> None

let picked db sent =
  let* id = theirs (text_of sent "track_id") in
  match Option.map Track.of_string id with
  | Some (Ok id) -> Command.failed (Tracks.find db id)
  | Some (Error _) | None -> Ok None

(* A presenter's tools find the song again by this text. *)
let written_as (place : Track.place) =
  match place.id with
  | Track.Video _ | Track.Spotify_song _ | Track.Local_file _ | Track.Vault_file _ -> Track.to_string place.id
  | Track.Apple_song _ | Track.Soundcloud_song _ -> place.address

type wanted = { song : string option; query : string }

type address = Pasted of Track.place | Selected of Track.place

(* Keep the identifying video id in the recorded request even when a page
   also sent a display title. Only a parsed address for the selected
   video can replace that title. A title may contain the same characters. *)
let selected_video (place : Track.place) text =
  let id = Track.to_string place.id in
  if String.equal text "" || List.compare_length_with (Text.scalars text) longest_words > 0 then Ok id
  else
    let* caption = one_line "query" ~most:longest_words text in
    match Track.of_link caption with
    | Some source when String.equal (Track.to_string source.id) id -> Ok id
    | Some _ | None ->
      let suffix = " (" ^ id ^ ")" in
      let most = min Radio_web_discovery.longest_caption (longest_words - String.length suffix) in
      if most <= 0 then Ok id
      else
        let title = Json.stripped (Text.beginning ~most caption) in
        one_line "query" ~most:longest_words (title ^ suffix)

let wanted db sent =
  let* known = picked db sent in
  let* video = theirs (video_of sent) in
  let* typed = theirs (optional_text sent "query") in
  let typed = Json.stripped typed in
  let pasted = Track.of_link typed in
  let footage = Option.fold pasted ~none:false ~some:(fun (place : Track.place) -> is_a_video place.id) in
  let links = Laws.link_order footage (Option.map (fun place -> Pasted place) pasted)
                (Option.map (fun place -> Selected place) video) in
  let asked = Laws.wished known links (if String.equal typed "" then None else Some typed) in
  theirs
    (match asked with
     | None -> Error "Name a song or paste its link"
     | Some (Laws.Our_song (kept : Tracks.kept)) ->
       let label = kept.about.de_artist ^ " - " ^ kept.about.de_title in
       let+ query = one_line "query" ~most:longest_words (Text.beginning ~most:longest_words label) in
       { song = Some (Track.to_string kept.id); query }
     | Some (Laws.Linked _ | Laws.Typed _) when List.compare_length_with (Text.scalars typed) longest_link_text > 0 ->
       Error "query is too long"
     | Some (Laws.Linked (Pasted place)) ->
       let+ query = one_line "query" ~most:longest_note (written_as place) in
       { song = None; query }
     | Some (Laws.Linked (Selected place)) ->
       let+ query = selected_video place typed in
       { song = None; query }
     | Some (Laws.Typed text) ->
       let+ query = one_line "query" ~most:longest_words text in
       { song = None; query })

(* -- Telling the presenter, and whoever else the cables reach. -- *)

let tell ~outputs db config (channel : Config.channel) request ~at =
  let* now = Presenters.now (Database.reading db) config channel ~at in
  let* binding = Signal.presenter_line ~outputs From_listener now.presenter in
  let about = [ "channel", `String channel.id; "request_id", `String request ] in
  let post = Signals.post db Radio_signals_laws.Listener_request
      ~key:(String.concat ":" [ "req"; channel.id; request ]) ~returns:(fun _ -> None) ~at in
  let host = Option.fold now.presenter ~none:`Null ~some:(fun presenter -> `String presenter) in
  let* told = post ~binding ~coalesce:("requests:" ^ channel.id) (about @ [ "host", host ]) () in
  if not (List.mem Signal.request_received outputs) then Ok told.wakes
  else
    (* One signal for each request. Nothing takes its place. *)
    let+ received = post ~binding:Signal.request_received about () in
    told.wakes || received.wakes

let reads_a_book ({ show; _ } : Schedule.on_air) =
  match show with Some show -> show.sh_reads | None -> false

let submission_of sent =
  match one_of sent "submission_id" with
  | None -> Ok None
  | Some (`String id) -> Result.map Option.some (Requests.submission id)
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) ->
    Error "submission_id must be a text"

let receipt_only sent submission =
  match one_of sent "receipt_only" with
  | None | Some (`Bool false) -> Ok false
  | Some (`Bool true) ->
    if Option.is_some submission then Ok true else Error "receipt_only requires a submission_id"
  | Some (`Assoc _ | `String _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) ->
    Error "receipt_only must be a boolean"

type operation = Request | Reaction
type stage = Begin_transaction | Read_station | Apply_submission | Commit_transaction

let diagnostic operation stage =
  let action = match operation with Request -> "request" | Reaction -> "reaction" in
  let failed_at = match stage with
    | Begin_transaction -> "begin_transaction"
    | Read_station -> "read_station"
    | Apply_submission -> "apply_submission"
    | Commit_transaction -> "commit_transaction" in
  Yojson.Safe.to_string (`Assoc [ "radio_listener", `String action; "failed_at", `String failed_at ])

let receive operation db ~now ~load ~warn sent act =
  (* Mark the operation we actually enter. SQLite and parser errors can
     include private text, and do not determine where the failure occurred. *)
  let stage = ref Begin_transaction in
  let result = Command.in_one_piece db ~now (fun writer ~now:at ->
    let reading = Database.reading writer in
    stage := Read_station;
    let* config = Command.failed (load reading) in
    stage := Apply_submission;
    let outcome =
      let* channel = theirs (channel config sent) in
      act writer config channel ~at in
    (match outcome with
     | Ok _ | Error (Command.Refused _) -> stage := Commit_transaction
     | Error (Command.Failed _) -> ());
    outcome) in
  match result with
  | Ok response -> response
  | Error (Command.Refused { reason; _ }) -> reject 400 reason
  | Error (Command.Failed _) ->
    warn (diagnostic operation !stage);
    reject 500 "Something went wrong here"

let submit db ~now ~load ~warn ~outputs sent =
  receive Request db ~now ~load ~warn sent (fun writer config channel ~at ->
    let* submission = theirs (submission_of sent) in
    let* checking = theirs (receipt_only sent submission) in
    let accepting = not checking && not (reads_a_book (Schedule.at config.zone channel (Instant.second at))) in
    let closed = reject 409 ~reason:"reading_programme" "Requests are closed while the station reads a book" in
    if not accepting && Option.is_none submission then Ok closed
    else
      let* listener = theirs (name_of sent) in
      let* note = theirs (note_of sent) in
      let* { song; query } = wanted (Database.reading writer) sent in
      let* added = Command.failed
          (Requests.add writer ~channel:channel.id ~listener ~query ~note ?song ?submission ~accepting ~at ()) in
      let receipt ~repeated ~wake (kept : Requests.kept) =
        let fields =
          [ "accepted", `Bool true; "request_id", `String kept.id; "channel", `String channel.id;
            "query", `String kept.query ] in
        let fields = if Option.is_some submission then ("repeated", `Bool repeated) :: fields else fields in
        { status = 201; body = `Assoc fields; notify = if wake then Some () else None } in
      match added with
      | Requests.Full -> Ok (reject 429 Requests.full_message)
      | Requests.Closed when checking ->
        Ok (reject 404 ~reason:"receipt_not_found" "No receipt yet for this submission")
      | Requests.Closed -> Ok closed
      | Requests.Submission_mismatch ->
        Ok (reject 409 ~reason:"submission_mismatch" "This submission is for another request")
      | Requests.Repeated kept -> Ok (receipt ~repeated:true ~wake:false kept)
      | Requests.Added kept ->
        let+ wake = Command.failed (tell ~outputs:(outputs ()) writer config channel kept.id ~at) in
        receipt ~repeated:false ~wake kept)

let kind_of sent =
  let* name = text_of sent "kind" in
  let is_it kind = Option.equal String.equal (Some (Reactions.kind_to_string kind)) name in
  Option.to_result ~none:"There is no such button" (List.find_opt is_it Reactions.kinds)

let start_of sent =
  match one_of sent "start" with
  | None | Some `Null -> Ok None
  | Some (`Int start) -> Ok (Some start)
  | Some (`Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `String _) -> Error "start must be a whole number"

let react db ~now ~load ~warn sent =
  receive Reaction db ~now ~load ~warn sent (fun writer config channel ~at ->
    let* kind = theirs (kind_of sent) in
    let* shown = theirs (start_of sent) in
    let start = (Schedule.at config.zone channel (Instant.second at)).starts and channel = channel.id in
    let counted = Laws.is_for_now shown start in
    let* () = if counted then Command.failed (Reactions.add writer ~channel ~start kind) else Ok () in
    let+ totals = Command.failed
        (Masc_result_list.map (fun kind ->
           let+ count = Reactions.count (Database.reading writer) ~channel ~start kind in
           Reactions.kind_to_string kind, `Int count) Reactions.kinds) in
    let counts = `Assoc totals in
    let notify = if counted then Some { channel; counts; at } else None in
    { status = 200; body = `Assoc [ "channel", `String channel; "reactions", counts ]; notify })

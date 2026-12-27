module Calendar = Radio_sounds_calendar
module Config = Radio_station.Config
module Database = Radio_store.Database
module Fields = Radio_store.Fields
module Json = Addon_records.Json
module Laws = Radio_reel_laws
module Mp3 = Radio_sounds_mp3
module Text = Radio_station.Text
module Voice = Radio_sounds_voice

open Result.Syntax

type clip = {
  title : string;
  notice : string;
  kind : Laws.kind;
  rule : Calendar.rule;
  first_label : string option;
  past_label : string option;
  file : Voice.t;
  sha256 : string;
  seconds : float;
  music_after : float option;
  whole_offset : bool;
  original : string option;
  checked : Fs_compat.owned_regular_file_snapshot;
}

type inspection = Unchecked | Interrupted | Validated

type library = {
  revision : Fs_compat.owned_regular_file_snapshot option;
  minutes : int list;
  recordings : clip list;
  inspection : inspection;
}

type t = {
  manifest : string;
  masters : string;
  folder : string;
  library : library Atomic.t;
}

type view = { reel : t; book : library; schedule : Calendar.t; matched : bool }

let prefix = "station-"
let most_bytes = 512 * 1024
let required = "station_reel_required"

let create ~manifest ~folder =
  let empty = { revision = None; minutes = []; recordings = []; inspection = Unchecked } in
  let masters = Filename.concat (Filename.dirname manifest) "station-breaks" in
  { manifest; masters; folder; library = Atomic.make empty }

(* A missing optional field and a JSON null differ in the calendar.
   Only music_after may explicitly say null. *)
let given read key fields =
  match List.assoc_opt key fields with
  | Some value -> Result.map Option.some (read key value)
  | None -> Ok None

let text read key value = Result.bind (Fields.as_text key value) read

let names read key fields =
  let* entries = given (Fields.as_list read) key fields in
  match entries with
  | None -> Ok []
  | Some [] -> Error (key ^ " cannot be empty")
  | Some entries -> Ok entries

let range first last key value =
  let* n = Fields.as_whole key value in
  if first <= n && n <= last then Ok n else Error (key ^ " is out of range")

let instant key value =
  let* date = Fields.as_text key value in
  (* The publisher retains ISO 8601 local times given to the minute.
     Ptime still checks the entire date, time and required offset. *)
  let date =
    if String.length date > 16 && date.[13] = ':'
       && (match date.[16] with '+' | '-' | 'Z' | 'z' -> true | _ -> false) then
      String.sub date 0 16 ^ ":00" ^ String.sub date 16 (String.length date - 16)
    else date in
  match Ptime.of_rfc3339 date with
  | Ok (time, offset, _) ->
    (* The approved timestamp still names the instant if projecting it
       to the station's offset would cross the end of year 9999. *)
    let _, ps = Ptime.Span.to_d_ps (Ptime.to_span time) in
    let frac_s = if Int64.rem ps 1_000_000_000_000L < 1_000_000L then 0 else 6 in
    let label = Ptime.to_rfc3339 ~frac_s ~tz_offset_s:(Option.value offset ~default:0) time in
    let label = match String.ends_with ~suffix:"Z" label with
      | true -> String.sub label 0 (String.length label - 1) ^ "+00:00"
      | false -> label in
    Ok (Ptime.to_float_s time, label)
  | Error _ -> Error (key ^ " needs a timestamp with a UTC offset")

let kind_name : Laws.kind -> string = function
  | Bumper -> "bumper"
  | Promo -> "promo"
  | Ad -> "ad"
  | Campaign -> "campaign"
  | Original -> "original"

let kind name =
  let choices = [ Laws.Bumper; Promo; Ad; Campaign; Original ] in
  Option.to_result ~none:"unknown station recording kind"
    (List.find_opt (fun value -> String.equal name (kind_name value)) choices)

let common = [ "title"; "notice"; "seconds"; "music_after"; "sha256" ]
let dated = [ "kind"; "channels"; "months"; "starts_at"; "ends_at"; "minute"; "original_sha256" ]

let calendar_rule fields minutes kind music =
  let* channels = names (text Text.slug) "channels" fields in
  let* months = names (range 1 12) "months" fields in
  let* first = given instant "starts_at" fields in
  let* past = given instant "ends_at" fields in
  let first_label = Option.map snd first and past_label = Option.map snd past in
  let first = Option.map fst first and past = Option.map fst past in
  let* minute = given (range 0 59) "minute" fields in
  let listed = List.is_empty minutes || Option.fold ~none:false ~some:(fun m -> List.mem m minutes) minute in
  let ordered = match first, past with Some a, Some b -> a < b | _ -> true in
  let dated = Option.is_some first && Option.is_some past in
  if not ordered then Error "a station recording ends before it can begin"
  else if not (Laws.accepts kind (Option.is_some minute) dated listed music) then
    Error "the recording's kind, booked minute, dates and introduction do not agree"
  else Ok ({ Calendar.channels; months; first; past; minute }, first_label, past_label)

let unrestricted clip =
  let rule = clip.rule in
  let dated = Option.is_some rule.first || Option.is_some rule.past in
  let targeted = not (List.is_empty rule.months && List.is_empty rule.channels) in
  Laws.evergreen clip.kind dated targeted

(* [probe_audio_duration] publishes ffprobe's duration. Since FFmpeg 8
   that omits the padding in an encoder tag. Older lists can instead
   match the full frames. Keep the 50 ms agreement check for both and
   give the clock a measurement of the checked bytes. *)
let measure sound declared music_after =
  let* lengths = Mp3.durations ~live:false sound in
  let agrees measured =
    measured >= 0.2 && measured <= 600. && Float.abs (declared -. measured) <= 0.05 in
  let inside seconds = Option.fold ~none:true
      ~some:(fun offset -> offset > 0. && offset < seconds) music_after in
  if not (Float.is_finite declared && declared > 0.) then Error "invalid declared length"
  else if not (inside declared) then
    Error "station music needs an introduction within the recording"
  else match lengths.gapless with
    | Some measured when agrees measured && inside measured -> Ok measured
    | _ when agrees lengths.encoded && inside lengths.encoded -> Ok lengths.encoded
    | _ -> Error "the declared length or introduction differs from the recording"

let description t version minutes fields =
  let* () = Fields.only (if version = 1 then common else common @ dated) fields in
  let* sha256 = Fields.need (text Text.sha256) "sha256" fields in
  let* title = Fields.need (text (Text.plain ~most:120)) "title" fields in
  let* notice = Fields.need (text (Text.spoken ~most:480)) "notice" fields in
  let* declared = Fields.need Fields.as_real "seconds" fields in
  let* music_after = Fields.may Fields.as_real "music_after" fields in
  let whole_offset = match List.assoc_opt "music_after" fields with
    | Some (`Int _) -> true
    | Some (`Null | `Assoc _ | `String _ | `List _ | `Intlit _ | `Bool _ | `Float _) | None -> false in
  let music = Option.is_some music_after in
  let* kind = match version with
    | 1 -> Ok (if music then Laws.Original else Bumper)
    | _ -> Fields.need (text kind) "kind" fields in
  let* rule, first_label, past_label = calendar_rule fields minutes kind music in
  let* original = given (text Text.sha256) "original_sha256" fields in
  if not music && Option.is_some original then Error "only a song names an original recording"
  else
    let* file = Option.to_result ~none:"invalid station recording name"
        (Voice.of_string (prefix ^ sha256 ^ ".mp3")) in
    let* sound = Voice.master ~folder:t.masters ~sha256 in
    let* seconds = measure sound declared music_after in
    let+ checked = Voice.install ~folder:t.folder file sound in
    { title; notice; kind; rule; first_label; past_label; file; sha256; seconds; music_after; whole_offset; original; checked }

let listed t minutes fields =
  let* () = Fields.only [ "version"; "clips" ] fields in
  let* version = Fields.need (range 1 2) "version" fields in
  let entry = Fields.as_object (description t version minutes) in
  let* clips = Fields.need (Fields.as_list entry) "clips" fields in
  let song clip = Laws.purpose clip.kind = Introduced in
  if Option.is_some (Json.repeated (List.map (fun clip -> clip.sha256) clips)) then
    Error "a station recording was listed twice"
  else if not (List.exists unrestricted clips && List.exists song clips) then
    Error "the station needs an unrestricted notice and introduced music"
  else Ok clips

let seen t =
  Result.map_error Fs_compat.owned_regular_file_read_error_to_string
    (Fs_compat.observe_owned_regular_file ~owner_uid:(Unix.geteuid ()) ~ownership_root:(Filename.dirname t.manifest)
       t.manifest)

let same = Option.equal Fs_compat.equal_owned_regular_file_snapshot

let published db present =
  let* known = Database.meta db required in
  match known, present with
  | Some "yes", false -> Error "the active station library was removed"
  | Some "yes", true | _, false -> Ok ()
  | _, true -> Database.transaction db (fun writer -> Database.set_meta writer required "yes")

let load t minutes revision =
  match revision with
  | None -> Ok []
  | Some _ ->
    let* text = Radio_station.File.read t.manifest ~most:most_bytes in
    let* text = Option.to_result ~none:"the station library disappeared" text in
    let* json = Json.of_string text in
    Fields.as_object (listed t minutes) "station-breaks.json" json

let refresh t db (station : Config.t) =
  let previous = Atomic.get t.library in
  let minutes = station.timed_minutes in
  let read () =
    let* revision = seen t in
    if previous.inspection = Validated && same revision previous.revision && minutes = previous.minutes then Ok previous
    else
      let* () = published db (Option.is_some revision) in
      let* recordings = load t minutes revision in
      let* later = seen t in
      if same revision later then Ok { revision; minutes; recordings; inspection = Validated }
      else Error "the station library changed during validation" in
  match read () with
  | Error why ->
    if previous.inspection <> Interrupted then
      ignore (Atomic.compare_and_set t.library previous { previous with inspection = Interrupted } : bool);
    Error why
  | Ok book ->
    if Atomic.compare_and_set t.library previous book then Ok ()
    else Error "another station library was published during validation"

let cached t clip =
  match Voice.look ~folder:t.folder clip.file with
  | Ok (Some stamp) -> Fs_compat.equal_owned_regular_file_snapshot stamp clip.checked
  | Ok None | Error _ -> false

let find book file = List.find_opt (fun clip -> clip.file = file) book.recordings

let available t file =
  if not (String.starts_with ~prefix (file : Voice.t :> string)) then None
  else
    let clip = find (Atomic.get t.library) file in
    Some (Option.fold ~none:false ~some:(cached t) clip)

let repair t file =
  let previous = Atomic.get t.library in
  let* clip = Option.to_result (find previous file) ~none:"unknown station recording" in
  if cached t clip then Ok ()
  else
    let* bytes = Voice.master ~folder:t.masters ~sha256:clip.sha256 in
    let* checked = Voice.install ~folder:t.folder file bytes in
    let replace c = if c.file = file then { c with checked } else c in
    let recordings = List.map replace previous.recordings in
    if Atomic.compare_and_set t.library previous { previous with recordings } then Ok ()
    else Error "the station library changed during repair"

let view reel (station : Config.t) =
  let book = Atomic.get reel.library in
  let matched = book.minutes = station.timed_minutes in
  let schedule = Calendar.create station (List.map (fun clip -> clip.rule) book.recordings) in
  { reel; book; schedule; matched }

let calendar view = view.schedule

let suspended view =
  view.book.inspection <> Validated || not view.matched || Atomic.get view.reel.library != view.book ||
  match seen view.reel with
  | Ok current -> not (same current view.book.revision)
  | Error _ -> true

let clips view = if suspended view then [] else view.book.recordings

let in_use t =
  let book = Atomic.get t.library in
  match book.inspection with
  | Unchecked -> None
  | Interrupted -> Some true
  | Validated -> Some (Option.is_some book.revision)

let installed view =
  Option.is_some view.book.revision && not (suspended view)

let current view =
  Atomic.get view.reel.library == view.book &&
  (view.book.inspection = Interrupted || not (suspended view))

type forecast = {
  interrupted : bool;
  stock : (clip * bool) list;
}

let forecast view =
  if not (current view) then Error "the station library is changing"
  else if view.book.inspection = Interrupted then
    let stock = List.map (fun clip -> clip, false) view.book.recordings in
    Ok (Some { interrupted = true; stock })
  else if Option.is_none view.book.revision then Ok None
  else
    (* An intact master can supply a missing play copy. The calendar
       never installs, repairs or touches the cache. *)
    let recoverable clip =
      cached view.reel clip ||
      Result.is_ok (Voice.master ~folder:view.reel.masters ~sha256:clip.sha256) in
    let stock = List.map (fun clip -> clip, recoverable clip) view.book.recordings in
    if current view then Ok (Some { interrupted = false; stock })
    else Error "the station library changed during the forecast"

let playable view clip ~paused ~channel ~at ~seconds ~continuing =
  if not (Laws.permitted paused continuing (unrestricted clip) && cached view.reel clip)
  then Ok false
  else Calendar.covers view.schedule clip.rule ~channel ~at ~seconds

let allowed view clip ~channel ~at ~seconds ~continuing =
  playable view clip ~paused:(suspended view) ~channel ~at ~seconds ~continuing

type supply =
  | Unpublished
  | Interrupted_supply
  | Available of { ready : bool; eligible : Yojson.Safe.t; expires_at : float option }

let counts clips =
  let add known (clip : clip) =
    let name = kind_name clip.kind in
    let before = Option.value ~default:0 (List.assoc_opt name known) in
    (name, before + 1) :: List.remove_assoc name known in
  `Assoc (List.rev_map (fun (name, n) -> name, `Int n) (List.fold_left add [] clips))

let inventory clips =
  let add seen clip = Laws.include_kind seen clip.kind in
  let ready = Laws.ready (List.fold_left add Laws.empty_supply clips) in
  let earlier known clip = match known, clip.rule.past with
    | None, bound | bound, None -> bound
    | Some a, Some b -> Some (Float.min a b) in
  let expires_at = List.fold_left earlier None clips in
  Available { ready; eligible = counts clips; expires_at }

(* The forecast may use a master recoverable later. This inventory
   checks the actual play copy. Check the same publication again after
   the last file rather than reopening the manifest for each clip. *)
let supply view ~channel ~at =
  let* _ = Radio_store.Instant.exact "station supply" at in
  let changed () = Error "the station library changed during the report" in
  if not (current view) then changed ()
  else match view.book.inspection, view.book.revision with
    | Unchecked, _ -> Error "the station library has not been checked"
    | Interrupted, _ -> Ok Interrupted_supply
    | Validated, None -> Ok Unpublished
    | Validated, Some _ ->
      let check clip =
        let+ ok = playable view clip ~paused:false ~channel ~at ~seconds:clip.seconds ~continuing:false in
        if ok then Some clip else None in
      let* eligible = Masc_result_list.map check view.book.recordings in
      let report = inventory (List.filter_map Fun.id eligible) in
      if current view then Ok report else changed ()

let ready view clip ~channel ~at =
  if not (List.memq clip view.book.recordings) then Ok false
  else allowed view clip ~channel ~at ~seconds:clip.seconds ~continuing:false

let continuing view file ~channel ~at ~seconds =
  match find view.book file with
  | None -> Ok false
  | Some clip -> allowed view clip ~channel ~at ~seconds ~continuing:true

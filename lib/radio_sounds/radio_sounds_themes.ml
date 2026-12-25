module Laws = Radio_themes_laws
module Mp3 = Radio_sounds_mp3
module Table = Radio_station.Table
module Text = Radio_station.Text
module Voice = Radio_sounds_voice

open Result.Syntax

type programme = { hour : int; title : string }

type timing =
  | Opening of { programme : programme; voice_from : float }
  | Signal of { beat : float }
  | Background

type cue = {
  channel : string;
  title : string;
  file : Voice.t;
  sha256 : string;
  seconds : float;
  timing : timing;
  checked : Fs_compat.owned_regular_file_snapshot;
}

type t = {
  manifest : string;
  folder : string;
  mutable read : Fs_compat.owned_regular_file_snapshot option;  (** The list that [cues] come from. *)
  mutable cues : cue list;
  mutable refused : bool;
}

let create ~manifest ~folder = { manifest; folder; read = None; cues = []; refused = false }

(* -- The list. -- *)

type kind = Openings | Signals | Backgrounds

let kinds = [ Openings; Signals; Backgrounds ]
let name = function Openings -> "opening" | Signals -> "signal" | Backgrounds -> "ambience"

let keys kind =
  let own = match kind with
    | Openings -> [ "start_hour"; "programme"; "talk_at" ]
    | Signals -> [ "bpm" ]
    | Backgrounds -> [] in
  [ "channel"; "title"; "sha256" ] @ own

let most_bytes = 512 * 1024
let longest_title = 160
let last_hour = 23
let seconds_in_a_minute = 60.

let nanoseconds seconds = Float.to_int (Float.round (Float.max 0. seconds *. 1e9))
let seconds_of nanoseconds = Float.of_int nanoseconds /. 1e9

let all_of keys (row : Table.table) =
  let* () = Table.only keys row in
  match List.find_opt (fun key -> Option.is_none (Table.find row key)) keys with
  | Some key -> Table.error "%s has no %s" row.place key
  | None -> Ok ()

let above_zero (row : Table.table) key = match Option.bind (Table.find row key) Table.number_of with
  | Some value when Float.is_finite value && value > 0. -> Ok value
  | Some _ | None -> Table.error "%s.%s must be a number above zero" row.place key

let title row key = Table.required (Text.plain ~most:longest_title) row key

let timing kind (row : Table.table) ~seconds = match kind with
  | Openings ->
    let* hour = Table.whole ~most:last_hour ~default:0 row "start_hour" in
    let* title = title row "programme" in
    let* voice_from = above_zero row "talk_at" in
    if voice_from < seconds then Ok (Opening { programme = { hour; title }; voice_from })
    else Table.error "%s.talk_at is not within the recording" row.place
  | Signals ->
    let* minute = above_zero row "bpm" in
    let beat = seconds_in_a_minute /. minute in
    if beat <= seconds && nanoseconds beat > 0 then Ok (Signal { beat })
    else Table.error "%s does not last for a whole beat" row.place
  | Backgrounds -> Ok Background

let approved t (row : Table.table) sha256 =
  let master = Filename.concat (Filename.dirname t.manifest) (Filename.concat "programme-music" (sha256 ^ ".mp3")) in
  let* sound = Radio_station.File.read master ~most:Voice.most_bytes in
  match sound with
  | None -> Table.error "%s names a recording that is not there" row.place
  | Some sound when String.equal Digestif.SHA256.(to_hex (digest_string sound)) sha256 -> Ok sound
  | Some _ -> Table.error "%s names a recording with other contents" row.place

(* A file has the name of everything the list says of it. *)
let file kind (row : Table.table) =
  let field (key, value) = match Table.text_of value, Table.whole_of value, Table.number_of value with
    | Some text, _, _ -> Ok (key, `String text)
    | None, Some whole, _ -> Ok (key, `Int whole)
    | None, None, Some number -> Ok (key, `Float number)
    | None, None, None -> Table.error "%s.%s must be a text or a number" row.place key in
  let* fields = Masc_result_list.map field row.fields in
  let* digest = Addon_records.Json.digest_of_values [ `String (name kind); `Assoc fields ] in
  Option.to_result ~none:"a recording has no such name" (Voice.of_string ("theme-" ^ digest ^ ".mp3"))

let copied ~folder file sound =
  let* () = match Voice.read ~folder file ~most:Voice.most_bytes with
    | Ok (Some { content; _ }) when String.equal content sound -> Ok ()
    | Ok (Some _ | None) | Error _ -> Voice.save ~folder file sound in
  let* checked = Voice.look ~folder file in
  Option.to_result ~none:"the copy of a recording is gone" checked

let cue t kind row =
  let* row = Table.table (name kind) row in
  let* () = all_of (keys kind) row in
  let* channel = Table.required Text.slug row "channel" in
  let* title = title row "title" in
  let* sha256 = Table.required Text.sha256 row "sha256" in
  let* sound = approved t row sha256 in
  let* seconds = Mp3.seconds ~live:false sound in
  let* timing = timing kind row ~seconds in
  let* file = file kind row in
  let+ checked = copied ~folder:t.folder file sound in
  { channel; title; file; sha256; seconds; timing; checked }

(* A programme has one opening. The others may be several, but not the same one twice. *)
let place cue = match cue.timing with
  | Opening { programme; _ } -> Printf.sprintf "the opening of %s at %d" cue.channel programme.hour
  | Signal _ -> Printf.sprintf "a signal of %s, %s" cue.channel cue.sha256
  | Background -> Printf.sprintf "a background of %s, %s" cue.channel cue.sha256

let listed t text =
  let* document = Otoml_strings.parse text in
  let* document = Table.table (Filename.basename t.manifest) document in
  let* () = Table.only ("station_owned" :: List.map name kinds) document in
  let* owned = Table.flag document "station_owned" in
  let* () = if owned then Ok () else Error "only what the station owns may be listed" in
  let+ cues =
    Masc_result_list.map (fun kind ->
      Result.bind (Table.items document (name kind)) (Masc_result_list.map (cue t kind))) kinds in
  List.concat cues

let load t =
  let* text = Radio_station.File.read t.manifest ~most:most_bytes in
  let* cues = Option.fold ~none:(Ok []) ~some:(listed t) text in
  match Addon_records.Json.repeated (List.map place cues) with
  | Some place -> Table.error "%s is listed twice" place
  | None -> Ok cues

(* -- What the station has of it. -- *)

let seen t =
  Result.map_error Fs_compat.owned_regular_file_read_error_to_string
    (Fs_compat.observe_owned_regular_file ~owner_uid:(Unix.geteuid ()) ~ownership_root:(Filename.dirname t.manifest)
       t.manifest)

let same_file = Option.equal Fs_compat.equal_owned_regular_file_snapshot

let refresh t =
  let refuse reason =
    t.cues <- [];
    t.refused <- true;
    Error reason in
  match seen t with
  | Error reason -> refuse reason
  | Ok manifest when same_file manifest t.read && not t.refused -> Ok ()
  | Ok manifest ->
    let cues = load t in
    (match cues, seen t with
     | Error reason, _ | Ok _, Error reason -> refuse reason
     | Ok cues, Ok later ->
       (* One that changed meanwhile is read the next time. *)
       if same_file manifest later then begin
         t.read <- manifest;
         t.cues <- cues;
         t.refused <- false
       end;
       Ok ())

let cues t = t.cues
let find t file = List.find_opt (fun cue -> cue.file = file) t.cues

let up_to_date t = match seen t with
  | Ok manifest -> same_file manifest t.read
  | Error _ -> false

let ready t cue = match Voice.look ~folder:t.folder cue.file with
  | Ok (Some now) -> Fs_compat.equal_owned_regular_file_snapshot now cue.checked
  | Ok None | Error _ -> false

let use cue = match cue.timing with
  | Opening { programme; _ } -> Laws.Opens programme
  | Signal _ -> Laws.Signs
  | Background -> Laws.Fills

let same_programme (one : programme) (other : programme) =
  Int.equal one.hour other.hour && String.equal one.title other.title

let announcing t ~channel programme =
  let fits cue = cue.channel = channel && Laws.announces same_programme programme (use cue) && ready t cue in
  if t.cues <> [] && up_to_date t then List.find_opt fits t.cues else None

let backgrounds t ~channel =
  List.filter (fun cue -> cue.channel = channel && cue.timing = Background) t.cues

let background t ~channel ~last =
  match backgrounds t ~channel with
  | [] -> None
  | cues when up_to_date t ->
    let ready file = List.exists (fun cue -> cue.file = file && ready t cue) cues in
    Option.bind (Laws.next_in_turn ( = ) ready last (List.map (fun cue -> cue.file) cues)) (find t)
  | _ :: _ -> None

let way_out cue = match cue.timing with
  | Opening { voice_from; _ } -> Laws.From_point (nanoseconds voice_from)
  | Signal { beat } -> Laws.On_beat (nanoseconds beat)
  | Background -> Laws.Anywhere

let leaves t file ~started ~stops ~now =
  match Option.bind file (find t) with
  | None -> Float.max now stops
  | Some cue ->
    let whole = nanoseconds (stops -. started) in
    let at = Laws.leaves (way_out cue) (nanoseconds (now -. started)) whole in
    Float.max now (if at < whole then started +. seconds_of at else stops)

(* -- What others are told. -- *)

let mark cue = match cue.timing with
  | Opening { voice_from; _ } -> Openings, [ "talk_at", `Float voice_from ]
  | Signal { beat } -> Signals, [ "beat_seconds", `Float beat ]
  | Background -> Backgrounds, []

let on_air cue =
  let kind, mark = mark cue in
  `Assoc (("kind", `String (name kind)) :: mark)

let told cue = `Assoc ([ "title", `String cue.title; "seconds", `Float cue.seconds ] @ snd (mark cue))

let status t ~channel programme =
  let opening = Option.bind programme (fun programme -> announcing t ~channel (Some programme)) in
  let one kind = Option.map (fun cue -> name kind, told cue) in
  let backgrounds = match backgrounds t ~channel with
    | [] -> None
    | cues -> Some (name Backgrounds, `List (List.map told cues)) in
  `Assoc
    (("error", `Bool t.refused)
     :: List.filter_map Fun.id [ one Openings opening; one Signals (announcing t ~channel None); backgrounds ])

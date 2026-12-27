module Copy = Radio_store_copy
module Date = Radio_store_date
module Fields = Radio_store_fields
module Instant = Radio_store_instant
module Json = Addon_records.Json
module Laws = Radio_reserve_laws
module Text = Radio_station.Text
module Track = Radio_station.Track
module Names = Map.Make (String)

open Result.Syntax

type word = Say of string | Artist | Title | Month | Day
type credit = { printed : string; artist : string; title : string; note : string option }
type t = {
  channels : string list;
  retry_seconds : int;
  minimum : int;
  introductions : word list array;
  credits : credit Names.t;
  curator : string option;
}

let enabled t channel = List.mem channel t.channels
let minimum t = t.minimum
let retry_seconds t = t.retry_seconds
let curator t = t.curator

let same a b =
  a == b ||
  (a.channels = b.channels && a.retry_seconds = b.retry_seconds && a.minimum = b.minimum &&
   a.curator = b.curator && a.introductions = b.introductions && Names.equal ( = ) a.credits b.credits)

(* The four fields of the published format. Parse the template once,
   before a catalogue title can supply any text of its own. A doubled
   brace is literal. There is no evaluation of conversions or expressions. *)
let template text =
  let* text = Text.spoken ~most:600 text in
  let length = String.length text in
  let field = function
    | "artist" | "artist:" -> Ok Artist
    | "title" | "title:" -> Ok Title
    | "month" | "month:" -> Ok Month
    | "day" | "day:" -> Ok Day
    | _ -> Error "unknown reserve introduction field" in
  let phrase start stop words =
    if start = stop then words else Say (String.sub text start (stop - start)) :: words in
  let rec loop start pos words =
    if pos = length then
      let words = phrase start pos words in
      if List.mem Artist words && List.mem Title words then Ok (List.rev words)
      else Error "a reserve introduction must name the artist and title"
    else match text.[pos] with
      | ('{' | '}') as c when pos + 1 < length && text.[pos + 1] = c ->
        loop (pos + 2) (pos + 2) (phrase start (pos + 1) words)
      | '}' -> Error "unmatched closing brace in reserve introduction"
      | '{' ->
        (match String.index_from_opt text (pos + 1) '}' with
         | None -> Error "unclosed reserve introduction field"
         | Some close ->
           let* slot = field (String.sub text (pos + 1) (close - pos - 1)) in
           loop (close + 1) (close + 1) (slot :: phrase start pos words))
      | _ -> loop start (pos + 1) words in
  loop 0 0 []

let text read key value = Result.bind (Fields.as_text key value) read

(* Optional settings may be omitted. A supplied null is not an omission. *)
let optional read key fields =
  match List.assoc_opt key fields with
  | None -> Ok None
  | Some value -> Result.map Option.some (read key value)

let credit fields =
  let* () = Fields.only [ "match"; "artist"; "title"; "note" ] fields in
  let* printed = Fields.need (text (Text.plain ~most:400)) "match" fields in
  let* artist = Fields.need (text (Text.spoken ~most:120)) "artist" fields in
  let* title = Fields.need (text (Text.spoken ~most:180)) "title" fields in
  let+ note = optional (text (Text.spoken ~most:180)) "note" fields in
  { printed; artist; title; note }

let rec credits entries = function
  | [] -> Ok entries
  | (id, entry) :: rest ->
    let* key = Text.plain ~most:128 id in
    if Names.mem key entries then Error "repeated reserve credit"
    else
      let* value = Fields.as_object credit "credit" entry in
      credits (Names.add key value entries) rest

let positive key value =
  let* n = Fields.as_whole key value in
  if n > 0 then Ok n else Fields.refused key "positive"

let plan fields =
  let* () = Fields.only [ "version"; "channels"; "retry_seconds"; "min_seconds";
                          "introductions"; "credits"; "curator" ] fields in
  let* version = Fields.need Fields.as_whole "version" fields in
  if version <> 1 then Error "unknown music reserve version"
  else
    let* channels = Fields.need (Fields.as_list (text Text.slug)) "channels" fields in
    let* retry_seconds = Fields.need positive "retry_seconds" fields in
    let* minimum = Fields.need positive "min_seconds" fields in
    let* lines = Fields.need (Fields.as_list (text template)) "introductions" fields in
    let* credits = optional (Fields.as_object (credits Names.empty)) "credits" fields in
    let* curator = optional (text Text.handle) "curator" fields in
    if List.is_empty lines then Error "the station needs a reserve introduction"
    else Ok { channels = List.sort_uniq String.compare channels; retry_seconds; minimum;
              introductions = Array.of_list lines; credits = Option.value credits ~default:Names.empty; curator }

let read ~home =
  let name = "music-reserve.json" in
  let* file = Radio_station.File.read (Filename.concat home name) ~most:(512 * 1024) in
  match file with
  | None -> Ok None
  | Some body ->
    let* json = Json.of_string body in
    Result.map Option.some (Fields.as_object plan name json)

let label ~most value =
  let cleaned = String.map (function '[' | ']' | '<' | '>' -> ' ' | c -> c) value in
  Text.plain ~most (String.concat " " (Json.words cleaned))

let printed (song : Copy.recording) = song.artist ^ " - " ^ song.title

let introduction t (song : Copy.recording) ~script ~midnight ~aired =
  let* artist, title, note = match Names.find_opt (Track.to_string song.track) t.credits with
    | Some c when String.equal c.printed (printed song) -> Ok (c.artist, c.title, c.note)
    | Some _ | None ->
      let* artist = label ~most:120 song.artist in
      let+ title = label ~most:180 song.title in
      artist, title, None in
  let* digest = Json.digest_of_values [ `String "reserve-introduction"; `String script; `Int midnight ] in
  let index = int_of_string ("0x" ^ String.sub digest 0 8) mod Array.length t.introductions in
  let render = function
    | Say text -> text
    | Artist -> artist
    | Title -> title
    | Month -> string_of_int (Date.month aired)
    | Day -> string_of_int (Date.day_of_month aired) in
  let line = String.concat "" (List.map render t.introductions.(index)) in
  Text.spoken ~most:600 (Option.fold ~none:line ~some:(fun note -> line ^ " " ^ note) note)

type 'a candidate = {
  item : 'a;
  song : Copy.recording;
  reserved : bool;
  playable : bool;
  recent : bool;
}

type history = { latest : float; last_start : string -> (float, string) result }
type 'a choice = { chosen : 'a; last_heard : float option }

let supply t entry = Laws.supply_of t.minimum entry.song.seconds entry.reserved entry.playable entry.recent

let room_for ~room ~step ~seconds =
  if room <= 0. then Ok false
  else
    let* remaining = Instant.duration "time left for the reserve" room in
    let* length = Instant.duration "reserve song" (float_of_int seconds) in
    let* crossing = Instant.duration "handover to the reserve song" step in
    if crossing > max_int - length then Error "the reserve song overflows the station clock"
    else Ok (Laws.room_for_words remaining length crossing)

let time_left ~room ~step (song : Copy.recording) = room_for ~room ~step ~seconds:song.seconds

let rec candidates t ~room ~step fresh resting = function
  | [] -> Ok (fresh, resting)
  | entry :: rest ->
    let keep = candidates t ~room ~step in
    let add map =
      let id = Track.to_string entry.song.track in
      if Names.mem id fresh || Names.mem id resting then Error "repeated reserve upload"
      else Ok (Names.add id entry.item map) in
    match supply t entry with
    | Blocked -> keep fresh resting rest
    | (Fresh | Resting) as status ->
      let* fits = time_left ~room ~step entry.song in
      if not fits then keep fresh resting rest
      else if status = Fresh then
        let* fresh = add fresh in
        keep fresh resting rest
      else
        let* resting = add resting in
        keep fresh resting rest

let revisit history resting =
  if Names.is_empty resting then Ok None
  else
    let* history = history () in
    let* latest = Instant.exact "last song on the channel" history.latest in
    let heard (upload, _) =
      let* at = history.last_start upload in
      let+ heard = Instant.exact "last play of the same song" at in
      { Laws.upload; heard } in
    let* starts = Masc_result_list.map heard (Names.bindings resting) in
    match Laws.oldest latest starts with
    | None -> Ok None
    | Some play ->
      let+ chosen = Option.to_result ~none:"no reserve recording for this play"
          (Names.find_opt play.upload resting) in
      Some { chosen; last_heard = Some (Instant.instant play.heard) }

let choose t ~room ~step ~wanted ~draw ~history entries =
  let* fresh, resting = candidates t ~room ~step Names.empty Names.empty entries in
  let take chosen = Some { chosen; last_heard = None } in
  match Laws.choose wanted (fun id -> Names.mem id fresh) (not (Names.is_empty fresh)) with
  | Listed id -> Ok (Option.bind (Names.find_opt id fresh) take)
  | Draw ->
    let pool = Array.of_list (Names.bindings fresh) in
    let n = Array.length pool in
    let i = draw n in
    if i < 0 || i >= n then Error "reserve draw outside the available recordings"
    else Ok (take (snd pool.(i)))
  | Revisit -> revisit history resting

let instant = function
  | None -> Ok None
  | Some at -> Result.map Option.some (Instant.exact "reserve broadcast time" at)

let still_free t entry ~previous ~current =
  let* previous = instant previous in
  let+ current = instant current in
  Laws.still_free (supply t entry) previous current

let promised ~owned ~playable ~stop ~deadline =
  let* stop = Instant.exact "end of promised song" stop in
  let+ deadline = instant deadline in
  Laws.promised owned playable stop deadline

module Date = Radio_store_date
module File = Radio_station.File
module Json = Addon_records.Json
module Laws = Radio_briefs_laws
module Text = Radio_station.Text

open Radio_store_fields

let ( let* ) = Result.bind

(* -- Addresses. -- *)

let most_in_an_address = 2048

type address = { host : string; path : string; rest : string }

(* An https address with nothing but a name before the path: no port, no user, and
   as a browser writes it. *)
let address text =
  let* _ = Text.https_url text in
  let* line = Text.plain ~most:most_in_an_address text in
  match Text.after "https://" text with
  | Some written when String.equal line text ->
    let ends_at from chars =
      Option.value ~default:(String.length written)
        (List.find_opt (fun index -> String.contains chars written.[index])
           (List.init (String.length written - from) (fun nth -> from + nth))) in
    let host_end = ends_at 0 "/?#" in
    let path_end = ends_at host_end "?#" in
    let host = String.sub written 0 host_end in
    if String.exists (function 'A' .. 'Z' | ':' | '\\' -> true | _ -> false) host then
      refused "its host" "written as a name"
    else
      Ok { host; path = String.sub written host_end (path_end - host_end);
           rest = String.sub written path_end (String.length written - path_end) }
  | Some _ | None -> refused "it" "an address without anything around it"

(* -- Rights. -- *)

type publisher = { channel_url : string; credit : string }
type rights = { publishers : (string * publisher) list; for_listeners : bool }

let none = { publishers = []; for_listeners = false }
let most_bytes = 524_288
let most_in_a_credit = 120

let publisher_of host fields =
  let* () = only [ "channel_url"; "credit" ] fields in
  let* channel_url = need as_text "channel_url" fields in
  let* credit = need as_text "credit" fields in
  let* _ = Text.plain ~most:most_in_a_credit credit in
  let* channel = address channel_url in
  let* there = address ("https://" ^ host) in
  if not (String.equal there.host host) then refused host "the name of a host"
  else if String.equal channel.host "www.youtube.com" && channel.path <> "" && channel.rest = "" then
    Ok { channel_url; credit }
  else refused "channel_url" "the address of a channel on YouTube"

let publishers_of fields =
  let* () = only (List.map fst fields) fields in
  let publisher (host, said) =
    Result.map (fun publisher -> host, publisher) (as_object (publisher_of host) host said) in
  Masc_result_list.map publisher fields

let rights_of fields =
  let* () = only [ "publishers"; "listener_playback" ] fields in
  let* publishers = need (as_object publishers_of) "publishers" fields in
  let* for_listeners = match List.assoc_opt "listener_playback" fields with
    | None -> Ok false
    | Some said -> as_choice "listener_playback" said in
  Ok ({ publishers; for_listeners } : rights)

let rights ~file =
  let* text = File.read file ~most:most_bytes in
  match text with
  | None -> Ok none
  | Some text ->
    Result.map_error (fun reason -> Printf.sprintf "%s cannot be used: %s" file reason)
      (Result.bind (Json.of_string text) (as_object rights_of "the file"))

(* -- A passage. -- *)

type t = {
  video : string;
  transcript_url : string;
  corroboration_url : string;
  published_on : string;
  before : string;
  passage : string;
  after : string;
  start_ms : int;
  end_ms : int;
  duration_ms : int;
  publisher : publisher;
  for_listeners : bool;
}

type refusal =
  | Unreadable of string
  | Not_a_passage
  | Not_published_yet
  | Not_an_article of string
  | Only_one_source
  | Unknown_publisher
  | On_another_channel

type request = t

let asked_for =
  [ "video_id"; "transcript_url"; "corroboration_url"; "published_on"; "before"; "passage"; "after"; "start_ms";
    "end_ms"; "duration_ms" ]

let most_words = 600

(* What a browser can count to without a mistake. *)
let longest = (1 lsl 53) - 1

let words key fields =
  let* text = need as_text key fields in
  Result.map (fun _ -> text) (Text.plain ~most:most_words text)

let milliseconds key fields =
  let* number = need as_whole key fields in
  if 0 <= number && number <= longest then Ok number else refused key "a length of time"

let article key fields =
  let* text = need as_text key fields in
  let* { host; path; _ } = address text in
  if String.contains text '\\' || String.for_all (Char.equal '/') path then refused key "an article"
  else Ok (text, host)

let read what = Result.map_error (fun reason -> Unreadable reason) what
let the_article key fields = Result.map_error (fun _ -> Not_an_article key) (article key fields)

let request (rights : rights) ~today asked =
  let* fields = read (as_object Result.ok "a passage" asked) in
  let* () = read (only asked_for fields) in
  let* video = read (Result.bind (need as_text "video_id" fields) Text.video_id) in
  let* start_ms = read (milliseconds "start_ms" fields) in
  let* end_ms = read (milliseconds "end_ms" fields) in
  let* duration_ms = read (milliseconds "duration_ms" fields) in
  let* () = if Laws.is_a_part start_ms end_ms duration_ms then Ok () else Error Not_a_passage in
  let* published_on = read (need as_text "published_on" fields) in
  let* day = read (Date.of_string published_on) in
  let* () = if Date.compare day today <= 0 then Ok () else Error Not_published_yet in
  let* before = read (words "before" fields) in
  let* passage = read (words "passage" fields) in
  let* after = read (words "after" fields) in
  let* transcript_url, host = the_article "transcript_url" fields in
  let* corroboration_url, another = the_article "corroboration_url" fields in
  let* () = if String.equal host another then Error Only_one_source else Ok () in
  let* publisher = Option.to_result (List.assoc_opt host rights.publishers) ~none:Unknown_publisher in
  Ok
    { video; transcript_url; corroboration_url; published_on; before; passage; after; start_ms; end_ms; duration_ms;
      publisher; for_listeners = rights.for_listeners }

let video request = request.video

let confirmed request ~channel = match channel with
  | Some channel when String.equal channel request.publisher.channel_url -> Ok request
  | Some _ | None -> Error On_another_channel

let still_allowed (rights : rights) excerpt =
  let is_its_publisher host = match List.assoc_opt host rights.publishers with
    | Some { channel_url; credit } ->
      String.equal channel_url excerpt.publisher.channel_url && String.equal credit excerpt.publisher.credit
    | None -> false in
  match address excerpt.transcript_url with
  | Ok { host; _ } -> is_its_publisher host && (rights.for_listeners || not excerpt.for_listeners)
  | Error _ -> false

(* -- In the records. -- *)

let fields excerpt : Radio_store_fields.fields =
  [ "video_id", `String excerpt.video; "transcript_url", `String excerpt.transcript_url;
    "corroboration_url", `String excerpt.corroboration_url; "published_on", `String excerpt.published_on;
    "before", `String excerpt.before; "passage", `String excerpt.passage; "after", `String excerpt.after;
    "start_ms", `Int excerpt.start_ms; "end_ms", `Int excerpt.end_ms; "duration_ms", `Int excerpt.duration_ms;
    "publisher",
    `Assoc
      [ "channel_url", `String excerpt.publisher.channel_url; "credit", `String excerpt.publisher.credit ];
    "listener_playback", `Bool excerpt.for_listeners ]

let to_json excerpt = `Assoc (fields excerpt)

let of_fields fields =
  let publisher fields =
    let* channel_url = need as_text "channel_url" fields in
    let* credit = need as_text "credit" fields in
    Ok { channel_url; credit } in
  let* video = need as_text "video_id" fields in
  let* transcript_url = need as_text "transcript_url" fields in
  let* corroboration_url = need as_text "corroboration_url" fields in
  let* published_on = need as_text "published_on" fields in
  let* before = need as_text "before" fields in
  let* passage = need as_text "passage" fields in
  let* after = need as_text "after" fields in
  let* start_ms = need as_whole "start_ms" fields in
  let* end_ms = need as_whole "end_ms" fields in
  let* duration_ms = need as_whole "duration_ms" fields in
  let* publisher = need (as_object publisher) "publisher" fields in
  let* for_listeners = need as_choice "listener_playback" fields in
  Ok
    { video; transcript_url; corroboration_url; published_on; before; passage; after; start_ms; end_ms; duration_ms;
      publisher; for_listeners }

let of_json = as_object of_fields "a passage"

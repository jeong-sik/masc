module Json = Addon_records.Json
module Table = Radio_station.Table
module Text = Radio_station.Text

open Result.Syntax

type date_field = Pub_date | Dc_date

type publisher = {
  prefix : string;
  tail : Re.re;
  title_suffix : string;
  date : date_field;
}

type section =
  | Local
  | Politics
  | World
  | Society
  | Culture
  | Entertainment

type t = {
  id : string;
  publisher : publisher;
  credit : string;
  address : string;
  section : section;
  lifetime : int;
  campaign : string;
}

let section_to_string = function
  | Local -> "local"
  | Politics -> "politics"
  | World -> "world"
  | Society -> "society"
  | Culture -> "culture"
  | Entertainment -> "entertainment"

let read_section name =
  let sections = [ Local; Politics; World; Society; Culture; Entertainment ] in
  List.find_opt (fun section -> String.equal (section_to_string section) name) sections
  |> Option.to_result ~none:"is not a news section"

let read_date_field = function
  | "pubDate" -> Ok Pub_date
  | "dc:date" -> Ok Dc_date
  | _ -> Error "must be pubDate or dc:date"

let date_field publisher = publisher.date

(* Durations must fit in the span of the publication calendar. *)
let calendar = Ptime.diff Ptime.max Ptime.min

let seconds table key =
  match Option.bind (Table.find table key) Table.whole_of with
  | Some value when value > 0 && Ptime.Span.compare (Ptime.Span.of_int_s value) calendar <= 0 -> Ok value
  | Some _ | None -> Table.error "%s.%s must be a positive whole number of seconds in range" table.place key

let path_only path =
  let reserved = function '?' | '#' | '\\' | '%' | '\000' .. ' ' | '\127' -> true | _ -> false in
  let dot = function "." | ".." -> true | _ -> false in
  not (String.exists reserved path || List.exists dot (String.split_on_char '/' path))

(* Reconstruct the allowed address from its DNS name and literal path.
   Credentials, ports (even an empty one), queries and fragments have no
   place in either the fetch URL or the fixed part of an article URL. *)
let address value =
  let* url = Text.https_address value in
  let uri = Uri.of_string url in
  let* host = Option.to_result (Uri.host uri) ~none:"needs a host" in
  let* domain = Result.bind (Domain_name.of_string host) Domain_name.host
    |> Result.map_error (fun _ -> "needs a DNS host") in
  let origin = "https://" ^ Domain_name.to_string (Domain_name.canonical domain) ^ "/" in
  match Text.after "/" (Uri.path uri) with
  | Some path when String.equal value (origin ^ path) && path_only path -> Ok value
  | Some _ | None -> Error "must be an HTTPS host and a literal path"

let article_tail pattern =
  let* _ = Text.plain ~most:max_int pattern in
  try
    let tail = Re.compile (Re.seq [ Re.bos; Re.no_group (Re.Perl.re pattern); Re.eos ]) in
    if Re.execp tail "" then Error "must require an article path" else Ok tail
  with Re.Perl.Parse_error | Re.Perl.Not_supported | Invalid_argument _ ->
    Error "is not a supported article path expression"

(* A leading space in a title suffix is part of the publisher's separator. *)
let suffix value =
  if String.equal value "" then Ok value
  else let+ _ = Text.plain ~most:max_int value in value

let publisher table =
  let* () = Table.only [ "id"; "article_prefix"; "article_tail"; "title_suffix"; "date_field" ] table in
  let* id = Table.required Text.slug table "id" in
  let* prefix = Table.required address table "article_prefix" in
  let* tail = Table.required article_tail table "article_tail" in
  let* title_suffix = Table.required suffix table "title_suffix" in
  let+ date = Table.required read_date_field table "date_field" in
  id, { prefix; tail; title_suffix; date }

let feed publishers table =
  let* () = Table.only [ "id"; "publisher"; "credit"; "url"; "section"; "lifetime_seconds"; "rss_suffix" ] table in
  let* id = Table.required Text.slug table "id" in
  let* name = Table.required Text.slug table "publisher" in
  let* publisher = Option.to_result (List.assoc_opt name publishers) ~none:("Unknown news publisher " ^ name) in
  let* credit = Table.required (Text.plain ~most:max_int) table "credit" in
  let* address = Table.required address table "url" in
  let* section = Table.required read_section table "section" in
  let* lifetime = seconds table "lifetime_seconds" in
  let+ campaign = Table.required suffix table "rss_suffix" in
  { id; publisher; credit; address; section; lifetime; campaign }

let rows root name read =
  let* entries = Table.items root name in
  let row index entry =
    let* table = Table.table (Printf.sprintf "%s[%d]" name index) entry in
    read table in
  match entries with
  | [] -> Table.error "%s needs a nonempty list of %s" root.place name
  | _ :: _ -> Masc_result_list.mapi row entries

let unique field values =
  match Json.repeated values with
  | Some _ -> Table.error "%s occurs twice" field
  | None -> Ok ()

type settings = {
  feeds : t list;
  preview_concurrency : int;
  preview_limits : Markup_document.html_limits;
  refresh_seconds : int;
  request_timeout_seconds : int;
  edition_timeout_seconds : int;
}

let settings text =
  let* document = Otoml_strings.parse text in
  let* root = Table.table "news-sources.toml" document in
  let* () = Table.only [ "refresh_seconds"; "request_timeout_seconds"; "edition_timeout_seconds";
                         "reader_timeout_seconds"; "preview_concurrency"; "max_html_errors";
                         "max_parse_cpu_seconds"; "max_parse_allocated_mib"; "publishers"; "feeds" ] root in
  let limit key least =
    match Option.bind (Table.find root key) Table.whole_of with
    | Some n when n >= least -> Ok n
    | Some _ | None -> Table.error "%s.%s must be an integer of at least %d" root.place key least in
  let* preview_concurrency = limit "preview_concurrency" 1 in
  let* recoveries = limit "max_html_errors" 0 in
  let* cpu_seconds = limit "max_parse_cpu_seconds" 1 in
  let* allocated_mib = limit "max_parse_allocated_mib" 1 in
  let preview_limits = { Markup_document.recoveries; cpu_seconds; allocated_mib } in
  let* refresh_seconds = seconds root "refresh_seconds" in
  let* request_timeout_seconds = seconds root "request_timeout_seconds" in
  let* edition_timeout_seconds = seconds root "edition_timeout_seconds" in
  let* reader_timeout_seconds = seconds root "reader_timeout_seconds" in
  let* () =
    if request_timeout_seconds < edition_timeout_seconds && edition_timeout_seconds < reader_timeout_seconds
    then Ok ()
    else Table.error "%s requires request_timeout_seconds < edition_timeout_seconds < reader_timeout_seconds"
        root.place in
  let* publishers = rows root "publishers" publisher in
  let* () = unique "Publisher id" (List.map fst publishers) in
  let* () = unique "Article prefix" (List.map (fun (_, p) -> p.prefix) publishers) in
  let* feeds = rows root "feeds" (feed publishers) in
  let* () = unique "Feed id" (List.map (fun f -> f.id) feeds) in
  let+ () = unique "Feed URL" (List.map (fun f -> f.address) feeds) in
  { feeds; preview_concurrency; preview_limits; refresh_seconds; request_timeout_seconds; edition_timeout_seconds }

let catalog text =
  let+ parsed = settings text in
  parsed.feeds, parsed.refresh_seconds

let { feeds = all; preview_concurrency; preview_limits; refresh_seconds; request_timeout_seconds;
      edition_timeout_seconds } =
  match settings Radio_data.News_sources.text with
  | Ok bundled -> bundled
  | Error reason -> invalid_arg ("news-sources.toml: " ^ reason)

let find id = List.find_opt (fun feed -> String.equal feed.id id) all

let is_article publisher address =
  match Text.after publisher.prefix address with
  | None -> false
  | Some path -> Re.execp publisher.tail path && path_only path

let page_title publisher title =
  Option.value (Filename.chop_suffix_opt ~suffix:publisher.title_suffix title) ~default:title

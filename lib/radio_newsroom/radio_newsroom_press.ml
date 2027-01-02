module Clock = Radio_store.Clock
module Command = Radio_store.Command
module Config = Radio_station.Config
module Desk = Radio_newsroom_desk
module Feeds = Radio_reports.Feeds
module Fields = Radio_store.Fields
module Instant = Radio_store.Instant
module Laws = Radio_newsroom_laws
module News = Radio_news_laws
module Presenters = Radio_store.Presenters
module Script = Radio_store.Script
module Shows = Radio_store.Shows
module Signal = Radio_store.Signal
module Story = Radio_store.Story
module Wire = Radio_store.Wire

open Result.Syntax

let text s = `String s

let reader (ctx : Clock.context) ~actor ~current =
  let member = Option.fold ~none:false ~some:(fun name -> List.mem name ctx.station.newsroom) actor in
  let presenting = Option.fold ~none:false ~some:(fun name -> ctx.place.presenter = Some name) actor in
  Laws.readership (Option.is_none actor) current member presenting

let source (item : Story.kept) =
  Option.to_result item.source ~none:"a wire lead has no publisher"

let identify (item : Story.kept) =
  [ "id", text item.id; "title", text item.title; "untrusted_content", `Bool true ]

let lead item =
  let+ publisher = source item in
  `Assoc (identify item @
    [ "publisher", text publisher.credit.cr_publisher; "url", text publisher.url;
      "published_at", `Float publisher.published_at; "expires_at", `Float (Instant.instant publisher.credit.cr_until) ])

(* Both the public list and the recommendation use the same active
   editions. A recommendation can be older than the first three leads. *)
module Editions = Map.Make (String)

let recommendation db (ctx : Clock.context) articles =
  let* picks = Story.recommended db ~channel:ctx.place.channel.id ~editor:ctx.station.news_editor ~at:ctx.at in
  let index = List.fold_left (fun all (item : Story.kept) -> Editions.add item.id item all)
      Editions.empty articles in
  let rec first = function
    | [] -> Ok `Null
    | (pick : Story.pick) :: rest ->
      match Editions.find_opt pick.story index with
      | None -> first rest
      | Some item ->
        let* publisher = source item in
        let* edition = Story.edition item in
        let* held = Script.of_story db item.id in
        let same = Option.equal String.equal edition (Some pick.edition) in
        match Laws.display_until same (Option.is_none held) pick.pick.pk_until publisher.credit.cr_until with
        | None -> first rest
        | Some stop ->
          Ok (`Assoc
                ([ "item_id", text item.id; "title", text item.title; "source", Wire.written_source publisher;
                   "untrusted_content", `Bool true ] @ Wire.review pick ~until:(Instant.instant stop))) in
  first picks

let refresh = function
  | None -> `Null
  | Some (report : Desk.check) ->
    `Assoc
      [ "checked_at", `Float report.at;
        "available", `List (List.map text report.answered); "unavailable", `List (List.map text report.silent);
        "new_items", `Int report.fresh; "conflicts", `Int report.disputed ]

type overview = { pending : int; news : Yojson.Safe.t }

let overview desk db (ctx : Clock.context) ~actor ~current ~feeds ~outputs =
  let channel = ctx.place.channel.id and at = ctx.at in
  let who = reader ctx ~actor ~current in
  let selected = Story.feeds_of feeds channel in
  let* waiting = Story.list db ~channel ~state:News.Pending ~at ~feeds () in
  let* editor = match who with
    | Laws.Counts_only | Booth -> Ok []
    | Editorial ->
      let* line = Shows.editor_line ctx.station ~outputs ctx.station.news_editor in
      Ok [ "editor", Option.fold ~none:`Null ~some:text ctx.station.news_editor;
           "editor_wired", `Bool (Option.is_some line) ] in
  let* leads, chosen = match who with
    | Counts_only -> Ok ([], `Null)
    | Booth | Editorial ->
      let* articles = Wire.leads db ~channel ~at selected in
      let* leads = Masc_result_list.map lead (List.take 3 articles) in
      let+ chosen =
        if Laws.may_check who current ctx.place.channel.air.ch_enabled (Option.is_some selected)
        then recommendation db ctx articles
        else Ok `Null in
      leads, chosen in
  let news =
    `Assoc (editor @
      [ "config_error", `Bool (Option.is_none feeds || Option.is_some (Desk.settings_error desk));
        "refresh", refresh (Desk.checked_for desk ~channel ~feeds);
        "leads", `List leads; "editor_pick", chosen; "untrusted_content", `Bool true ]) in
  Ok { pending = List.length waiting; news }

type page = {
  state : News.state;
  offset : int;
  limit : int;
  edition : string option;
}

type selection = Headlines of int option | Deadlines of page | Lookup of string
type request = { channel : string; selection : selection }

let optional read name fields =
  if List.mem_assoc name fields then Result.map Option.some (Fields.need read name fields)
  else Ok None

let limit fields =
  let* count = optional Fields.as_whole "limit" fields in
  match count with
  | Some n when n < 1 || n > 100 -> Error "limit must be between 1 and 100"
  | Some _ | None -> Ok count

let deadlines fields =
  let* () = Fields.only [ "action"; "channel"; "limit"; "status"; "offset"; "edition" ] fields in
  let* count = limit fields in
  let* status = optional Fields.as_text "status" fields in
  let* state = match status with
    | None | Some "pending" -> Ok News.Pending
    | Some "approved" -> Ok News.Approved
    | Some _ -> Error "Only pending and approved news has a deadline" in
  let* offset = optional Fields.as_whole "offset" fields in
  let offset = Option.value offset ~default:0 in
  if offset < 0 then Error "offset must be nonnegative"
  else
    let+ edition = optional Fields.as_text "edition" fields in
    Deadlines { state; offset; limit = Option.value count ~default:10; edition }

let request fields =
  let invalid result = Result.map_error (fun reason -> Command.Refused { code = "invalid_input"; reason }) result in
  let* action = invalid (Fields.need Fields.as_text "action" fields) in
  let* selection = match action with
    | "headlines" ->
      let* () = invalid (Fields.only [ "action"; "channel"; "limit" ] fields) in
      let+ count = invalid (limit fields) in
      Headlines count
    | "leads" -> invalid (deadlines fields)
    | "lookup" ->
      let* () = invalid (Fields.only [ "action"; "channel"; "source_url" ] fields) in
      let* url = invalid (Fields.need Fields.as_text "source_url" fields) in
      if Addon_records.Json.is_blank url || String.contains url '\000' then
        Command.refused "invalid_input" "Choose a nonempty source_url"
      else Ok (Lookup url)
    | _ -> Command.refused "invalid_action" "Unknown newsroom action" in
  let+ channel = invalid (Result.bind (Fields.need Fields.as_text "channel" fields) Radio_station.Text.slug) in
  { channel; selection }

let headline item =
  let* publisher = source item in
  let+ feed = Option.to_result (Feeds.find publisher.credit.cr_source) ~none:"unknown wire publisher" in
  let fields = [ "status", text (Story.state_to_string item.state); "source", `Assoc (Wire.citation publisher) ] in
  Feeds.section_to_string feed.section, `Assoc (identify item @ fields)

let sections stories =
  let rec put ((section, item) as add) = function
    | [] -> [ section, [ item ] ]
    | (name, known) :: rest when String.equal name section -> (name, item :: known) :: rest
    | entry :: rest -> entry :: put add rest in
  let grouped = List.fold_left (fun groups item -> put item groups) [] stories in
  `Assoc (List.map (fun (name, items) -> name, `List (List.rev items)) grouped)

let headlines db (ctx : Clock.context) names count =
  let channel = ctx.place.channel.id and at = ctx.at in
  let* items = Wire.by_feed db ~channel ~at names in
  let rows = match count with None -> items | Some n -> List.take n items in
  let* stories = Masc_result_list.map headline rows in
  let content = sections stories in
  let+ edition = Signal.digest [ text "radio-headlines"; text channel; content ] in
  `Assoc [ "channel", text channel; "checked_at", `Float at; "timezone", text ctx.station.timezone;
           "edition", text edition; "sections", content ]

let deadline item =
  let+ publisher = source item in
  let record =
    [ "publisher", text publisher.credit.cr_publisher; "published_at", `Float publisher.published_at;
      "expires_at", `Float (Instant.instant publisher.credit.cr_until);
      "verified_at", Option.fold ~none:`Null ~some:(fun at -> `Float at) publisher.verified_at ] in
  `Assoc (identify item @ [ "source", `Assoc record ])

let by_deadline db (ctx : Clock.context) names page =
  let channel = ctx.place.channel.id and at = ctx.at in
  let state = page.state in
  let status = text (Story.state_to_string state) in
  let* items = Command.failed (Wire.by_deadline db ~channel ~state ~at (Some names)) in
  let* rows = Command.failed (Masc_result_list.map deadline items) in
  let* edition = Command.failed (Signal.digest [ text "radio-news-leads"; text channel; status; `List rows ]) in
  let same = Option.equal String.equal page.edition (Some edition) in
  if not (Radio_reel_laws.page (page.offset > 0) (Option.is_some page.edition) same) then
    Command.refused "leads_changed" "Refresh the first page of news leads"
  else
    let total = List.length rows in
    let leads = List.take page.limit (List.drop page.offset rows) in
    let after = page.offset + List.length leads in
    Ok (`Assoc
          [ "channel", text channel; "status", status; "edition", text edition; "checked_at", `Float at;
            "leads", `List leads; "total", `Int total; "next_offset", if after < total then `Int after else `Null ])

let lookup db (ctx : Clock.context) names url =
  let channel = ctx.place.channel.id in
  let* found = Command.failed (Wire.lookup db ~channel ~url ~at:ctx.at names) in
  match found with
  | Wire.No_lead -> Command.refused "not_found" "Use the exact URL of an active wire lead on this channel"
  | Off_feed -> Command.refused "source_unavailable" "The publisher or edition is no longer available"
  | Active item ->
    let* publisher = Command.failed (source item) in
    let* edition = Command.failed (Story.edition item) in
    let+ edition = Command.failed (Option.to_result ~none:"No edition for a wire lead" edition) in
    `Assoc [ "channel", text channel; "item_id", text item.id; "edition", text edition;
             "title", text item.title; "source", Wire.written_source publisher; "untrusted_content", `Bool true ]

let read db (station : Config.t) ~actor ~current ~feeds ~at request =
  let* () = Presenters.require_participant station ~by:actor in
  let* _ = Command.failed (Instant.exact "newsroom" at) in
  let names (ch : Config.channel) = String.equal ch.id request.channel in
  match List.find_opt names station.channels with
  | None -> Command.refused "unknown_channel" "Unknown channel"
  | Some ch ->
    let* ctx = Command.failed (Clock.inspect db station ch ~at) in
    let who = reader ctx ~actor ~current in
    let selected = Story.feeds_of feeds ch.id in
    match who, selected with
    | Laws.Counts_only, _ ->
      Command.refused "unauthorized_host" "Only the current presenter and newsroom can read leads"
    | (Booth | Editorial), Some names when Laws.may_check who current ch.air.ch_enabled true ->
      (match request.selection with
       | Headlines count -> Command.failed (headlines db ctx names count)
       | Deadlines page -> by_deadline db ctx names page
       | Lookup url -> lookup db ctx names url)
    | (Booth | Editorial), (None | Some _) ->
      Command.refused "source_unavailable" "Check the active channel and news feeds"

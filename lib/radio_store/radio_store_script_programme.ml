module Clock = Radio_store_clock_context
module Document = Radio_station.Document
module Json = Addon_records.Json
module Presenters = Radio_store_presenters
module Script = Radio_store_script
module Shifts = Radio_shifts_laws

open Result.Syntax

type t = { id : string; context : Radio_store_fields.fields }

(* An editorial identity covers the language and credits the writer
   saw. A new booking changes who may act even within the same show. *)
let of_context (ctx : Clock.context) =
  let { Presenters.channel; on_air; presenter; shift } = ctx.place in
  let show = match on_air.show with
    | None -> [ "title", `String channel.name ]
    | Some show ->
      let public = Document.for_a_listener ctx.station show ~first:on_air.starts ~past:on_air.ends in
      if show.sh_about.review_panel_sources then public @ [ "review_panel_sources", `Bool true ]
      else public in
  let context = show @ [ "language", `String ctx.station.language ] in
  let who = Option.fold ~none:`Null ~some:(fun name -> `String name) presenter in
  let* id = Json.digest_of_values [ `String "radio-programme"; `String channel.id; who; `Assoc context ] in
  let+ id = match shift with
    | Some { booking = Some booking; _ } -> Json.digest_of_values [ `String id; `String booking ]
    | Some { booking = None; _ } | None -> Ok id in
  { id; context }

let reply t ~ask =
  let+ id = Json.digest_of_values [ `String "radio-reply"; `String t.id; `String ask ] in
  { t with id }

let assigned db (ctx : Clock.context) ~outputs ~reader who =
  if not ctx.place.channel.air.ch_enabled || Option.is_none ctx.programme then Ok false
  else
    let* wired = Script.wired ~outputs who in
    let+ position = Presenters.position db ctx.station ctx.place.channel ~at:ctx.at who in
    let owner = Option.fold ~none:true ~some:(String.equal who) ctx.place.presenter in
    let desk = reader && List.mem who ctx.station.newsroom in
    Radio_scripts_laws.can_submit wired desk (Shifts.authority (Some position) = Shifts.Can_present) owner

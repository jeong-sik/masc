module Ask = Radio_store_ask
module Clock = Radio_store_clock
module Laws = Radio_scripts_laws
module Mode = Radio_store_mode
module Pages = Radio_store_script_pages
module Panel = Radio_panel_laws
module Script = Radio_store_script
module Talk = Radio_store_talk
module Transcript = Radio_store_transcript

open Result.Syntax

let previous db (kept : Script.kept) (version : Script.version) reference =
  Transcript.repeated db ~channel:kept.channel ~author:kept.script.sc_author ~reference version.copy

let editing ({ invited; latest; kept } : Pages.detail) = Laws.editing invited latest kept.script

let answer ((item : Ask.kept), decision) =
  match decision, Panel.reply (Ask.exchange item) with
  | Panel.Accepts, Some { pc_words = Some words; _ } when not (String.equal words "") ->
    Some (`Assoc [ "guest", `String item.ask.ak_guest; "text", `String words ])
  | Panel.Accepts, (None | Some _) | Panel.Passes, _ -> None

let prepared db (ctx : Clock.context) ({ kept; invited; latest } as detail : Pages.detail) =
  let channel = ctx.place.channel in
  let host = kept.script.sc_author in
  match ctx.programme, kept.version.beside with
  | Some programme, Some _ when channel.air.ch_enabled && String.equal channel.id kept.channel && editing detail ->
    let* live = Mode.on_air db in
    let* shared = Script.beside db ~channel:kept.channel ~author:host kept.version.copy in
    (match Laws.review_turn invited latest live kept.script kept.version.beside shared with
     | None -> Ok None
     | Some ask ->
       (* The key of the current audio programme belongs to the queued
          voices. The editorial assignment was checked at admission. *)
       let+ decisions = Talk.decided_early db ~channel:kept.channel ~host ~programme ~ask ~now:ctx.at () in
       List.find_map answer decisions)
  | None, _ | Some _, (None | Some _) -> Ok None

module Ask = Radio_store_ask
module Briefs = Radio_store_briefs
module Clock = Radio_store_clock
module Copy = Radio_store_copy
module Database = Radio_store_database
module Laws = Radio_scripts_laws
module Mode = Radio_store_mode
module Pages = Radio_store_script_pages
module Panel = Radio_panel_laws
module Script = Radio_store_script
module Talk = Radio_store_talk
module Transcript = Radio_store_transcript
module Unread = Radio_store_unread

open Result.Syntax

let previous db (kept : Script.kept) (version : Script.version) reference =
  Transcript.repeated db ~channel:kept.channel ~author:kept.script.sc_author ~reference version.copy

let editing ({ invited; latest; kept; _ } : Pages.detail) = Laws.editing invited latest kept.script

let answer ((item : Ask.kept), decision) =
  match decision, Panel.reply (Ask.exchange item) with
  | Panel.Accepts, Some { pc_words = Some words; _ } when not (String.equal words "") ->
    Some (`Assoc [ "guest", `String item.ask.ak_guest; "text", `String words ])
  | Panel.Accepts, (None | Some _) | Panel.Passes, _ -> None

let prepared db (ctx : Clock.context) ({ kept; invited; latest; _ } as detail : Pages.detail) =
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

let controller_ready db ~generation = Database.observe db (Unread.attach generation)

let stop writer = Database.invitations writer Unread.clear

type receipt = { script : string; revision : int; event : string }

let independent_passage ~id ~editor = function
  | Some (entry : Briefs.passage) ->
    String.equal id entry.id && not (String.equal entry.prepared_by editor)
  | None -> false

let receipt (detail : Pages.detail) ~passage =
  let kept = detail.kept in
  match detail.reader, kept.version.event with
  | None, _ | Some _, None -> None
  | Some editor, Some event ->
    let copy = kept.version.copy in
    let writer = Option.map (fun (story : Copy.story) -> story.author) (Copy.story copy) in
    let independent = match copy with
      | Presents { about = { excerpt = Some id; _ }; _ } ->
        independent_passage ~id ~editor passage
      | Presents { about = { excerpt = None; _ }; _ } | Answers _ | Reads _ -> true in
    let script = kept.script in
    if Laws.read_copy detail.invited detail.latest script editor writer independent then
      Some { script = script.sc_id; revision = script.sc_revision; event }
    else None

let returned db ~generation receipt =
  Database.observe db (Unread.opened ~generation ~script:receipt.script
                         ~revision:receipt.revision ~event:receipt.event)

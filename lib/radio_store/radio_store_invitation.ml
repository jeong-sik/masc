module Ask = Radio_store_ask
module Command = Radio_store_command
module Fields = Radio_store_fields
module Laws = Radio_panel_laws
module Panel = Radio_store_panel
module Presenters = Radio_store_presenters
module Script = Radio_store_script
module Talk = Radio_store_talk

open Result.Syntax

let text s = `String s

type question = {
  item : Ask.kept;
  event : string;
  identity : Fields.fields;
  summary : Fields.fields;
}

type t = Final of Yojson.Safe.t | Pending of question

(* The pointer, never the private words, lets the guest resume the
   review with the author tools. *)
let draft db ~reader item =
  let+ draft = Script.reply_draft db item ~reader in
  Option.map (fun (kept : Script.kept) ->
    let s = kept.script in
    `Assoc [ "script_id", text s.sc_id; "revision", `Int s.sc_revision;
             "state", text (Script.state_to_string s.sc_state) ]) draft

let answer db (item : Ask.kept) =
  let unconfirmed () =
    Command.refused "unconfirmed_reply" "The recorded answer cannot be confirmed" in
  match item.reply, Laws.reply (Ask.exchange item) with
  | Some line, Some p when Laws.named item.ask.ak_reply p.pc_id ->
    let* accepted = match item.review with
      | None -> Ok true
      | Some _ -> Command.failed (Script.was_accepted db item line) in
    if not accepted then unconfirmed ()
    else
      let started = Option.fold ~none:`Null ~some:(fun at -> `Float at) line.started_at in
      Ok [ "reply_segment_id", text p.pc_id; "started_at", started ]
  | Some _, _ | None, _ -> unconfirmed ()

(* A confirmed answer stays identifiable across a disconnect. Only
   a new decision still needs the output and the original context. *)
let resolve db ~installation ~event ~guest ~outputs ~now =
  let* known = Command.failed (Panel.invitation db ~installation ~event ~guest) in
  match known with
  | None -> Command.refused "unknown_invitation" "No matching invitation to this guest"
  | Some (item, output) ->
    let a = item.ask in
    let identity =
      [ "webhook_event_id", text event; "installation", text installation; "output", text output;
        "ask_id", text a.ak_id; "guest", text guest; "channel", text a.ak_channel;
        "thread_id", text a.ak_thread ] in
    let summary = identity @ [ "turn_index", `Int a.ak_turn; "state", text (Ask.state_to_string a.ak_state) ] in
    let final fields = Final (`Assoc (summary @ fields)) in
    match a.ak_state with
    | Answered ->
      let+ receipt = answer db item in
      final receipt
    | Declined | Withdrawn | Expired -> Ok (final [])
    | Open ->
      let* pointer = Command.failed (draft db ~reader:(Some guest) item) in
      match pointer with
      | Some script -> Ok (final [ "reply_script", script ])
      | None ->
        match Laws.question (Ask.exchange item) with
        | Some source when List.mem output outputs && Laws.named a.ak_question source.pc_id ->
          let+ current = Command.failed (Talk.context_holds db source.pc_id ~now) in
          if current then Pending { item; event; identity; summary } else final []
        | None | Some _ -> Ok (final [])

let read db station ~installation ~actor ~outputs ~now delivery =
  match actor with
  | None -> Command.refused "invalid_caller" "A guest delivery requires its Keeper"
  | Some guest ->
    let* () = Presenters.require_participant station ~by:actor in
    resolve db ~installation ~event:(Command.event delivery) ~guest ~outputs ~now

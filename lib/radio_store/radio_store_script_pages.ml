module Command = Radio_store_command
module Config = Radio_station.Config
module Fields = Radio_store_fields
module Laws = Radio_scripts_laws
module Presenters = Radio_store_presenters
module Script = Radio_store_script
module Summary = Radio_store_script_summary
module Text = Radio_station.Text

open Result.Syntax

type 'a form = {
  channel : string option;
  script : string option;
  archive : bool;
  before : string option;
  revision : int option;
  event : 'a option;
}

type request = Command.delivery form

let optional = Radio_store_script_form.optional

let parse fields =
  let* () = Fields.only [ "channel"; "script_id"; "include_closed"; "before";
                          "before_revision"; "webhook_event_id" ] fields in
  let* channel = optional (fun key value -> Result.bind (Fields.as_text key value) Text.slug) fields "channel" in
  let* script = optional Fields.as_token fields "script_id" in
  let* archive = optional Fields.as_choice fields "include_closed" in
  let* before = optional Fields.as_token fields "before" in
  let* revision = optional Fields.as_whole fields "before_revision" in
  let* event = optional Fields.as_text fields "webhook_event_id" in
  let archive = Option.value archive ~default:false in
  let single = Option.is_some script || Option.is_some event in
  if Option.fold ~none:false ~some:(fun n -> n < 1) revision then Error "Use a positive before_revision"
  else if not single && Option.is_some revision then Error "before_revision requires script_id"
  else if not single && Option.is_some before && not archive then Error "before requires include_closed"
  else Ok { channel; script; archive; before; revision; event }

let request ~grant args =
  match Fields.as_object parse "radio_scripts" args with
  | Error why -> Command.refused "invalid_input" why
  | Ok form ->
    let+ event = Command.delivery ~grant ~requested:form.event in
    { form with event }

type inputs = {
  current : Script.kept -> (bool, string) result;
  usable : Script.kept -> (bool, string) result;
  refusal : Script.kept -> string option;
}

let summary db ~refusal kept =
  Result.map (fun fields -> `Assoc fields) (Summary.summary db ~refusal kept)

let after_change db ~fits ~refusal kept =
  let* page = Command.failed (summary db ~refusal kept) in
  if fits page then Ok page
  else Error (Command.Failed "The script summary exceeds the reply limit")

let correction = Summary.correction

let pending db ~channel ~host ~current ~refusal =
  let* copies = Script.outstanding db ~channel ~author:host () in
  let rec first = function
    | [] -> Ok None
    | (kept : Script.kept) :: rest ->
      if not (Script.is_presenters kept) then first rest
      else
        let* live = current kept in
        if Laws.listed (Some host) false live kept.script then
          Result.map Option.some (summary db ~refusal kept)
        else first rest in
  first copies

(* These sizes belong to radio_scripts. A revision page can contain
   complete private feedback and the reply carries the text twice. *)
let page_size = 50
let history_size = 12

let ordinary db inputs ~actor (form : request) =
  let* rows =
    if form.archive then
      let* in_scope = match form.before with
        | None -> Ok true
        | Some id -> Script.belongs db ~channel:form.channel ~author:actor id in
      if in_scope then Script.all db ?channel:form.channel ?author:actor ?before:form.before ~most:page_size ()
      else Ok []
    else Script.outstanding db ?channel:form.channel ?author:actor () in
  let rec take left items cursor = function
    | _ when left = 0 -> Ok (List.rev items, if form.archive then cursor else `Null)
    | [] -> Ok (List.rev items, `Null)
    | (kept : Script.kept) :: rest ->
      let* current = if form.archive then Ok false else inputs.current kept in
      if Laws.listed actor form.archive current kept.script then
        let* item = summary db ~refusal:inputs.refusal kept in
        take (left - 1) (item :: items) (`String kept.script.sc_id) rest
      else take left items cursor rest in
  let+ items, next = take page_size [] `Null rows in
  let scope = match actor with
    | None -> []
    | Some _ ->
      [ "scope", `String "authored";
        "guidance", `String "This list contains your own scripts. For an assigned review, open radio_scripts with \
                             the full webhook_event_id from script_review in Work Events." ] in
  `Assoc ([ "scripts", `List items; "count", `Int (List.length items); "next_before", next ] @ scope)

let stale () = Command.refused "stale_script" "The delivery does not identify a current script revision"

let eligible db inputs kind ~actor (kept : Script.kept) =
  let s = kept.script in
  let* first = match s.sc_state with
    | In_review | Sent_back -> Command.failed (Script.may_be_opened db kept)
    | Queued | Cancelled -> Ok false in
  let* current = Command.failed (inputs.usable kept) in
  if Laws.open_notice kind actor current first s then Ok () else stale ()

let invitation db inputs ~actor delivery =
  let event = Command.event delivery in
  let* editor = Command.failed (Script.brought_to_the_editor db ~event) in
  match editor with
  | None -> Ok None
  | Some kept ->
    let+ () = eligible db inputs Laws.Invitation ~actor kept in
    Some kept

let delivered db station inputs ~installation ~actor ~delivery =
  let* editor = invitation db inputs ~actor delivery in
  match editor with
  | Some kept -> Ok (kept, Laws.Invitation)
  | None ->
    (* A returned decision points back to the author's ordinary
       shelf. Only a review invitation can admit an outside reader. *)
    let* () = Presenters.require_participant station ~by:(Some actor) in
    let event = Command.event delivery in
    let* author = Command.failed (Script.brought_back db ~installation ~event ~author:actor) in
    match author with
    | None -> stale ()
    | Some kept ->
      let+ () = eligible db inputs Laws.Returned ~actor kept in
      kept, Laws.Returned

let by_id db ~actor id =
  let* visible = Command.failed (Script.belongs db ~channel:None ~author:actor id) in
  let* found = if visible then Command.failed (Script.find db id) else Ok None in
  match found with
  | Some kept when Laws.on_shelf actor kept.script -> Ok kept
  | Some _ | None -> Command.refused "unknown_script" "No such script for this reader"

type detail = {
  kept : Script.kept;
  reader : string option;
  invited : bool;
  latest : bool;
}

type context = {
  inputs : inputs;
  previous : Script.kept -> Script.version -> string -> (Yojson.Safe.t option, string) result;
  more : detail -> (Fields.fields, string) result;
}

let history db (form : request) ~invitation (kept : Script.kept) =
  let* rows =
    if invitation then Ok []
    else Command.failed (Script.versions db kept.script.sc_id ?before:form.revision ~most:history_size ()) in
  let oldest = List.fold_left (fun _ (v : Script.version) -> Some v.revision) None rows in
  match Laws.history_for invitation (Option.is_some form.revision) kept.version rows oldest with
  | Some page -> Ok page
  | None -> Command.refused "invalid_input" "An invitation opens only the offered revision"

let detail db context ~actor ~invited ~fits (form : request) (kept : Script.kept) (versions, cursor) =
  let* summary = Summary.summary db ~refusal:context.inputs.refusal kept in
  let version (v : Script.version) =
    let+ body = Summary.version ~previous:(context.previous kept) v in
    v.revision, body in
  let* history = Masc_result_list.map version versions in
  let* extra = context.more { kept; reader = actor; invited; latest = Option.is_none form.revision } in
  let fields = summary @ [ "programme", `Assoc kept.context ] in
  let reserved = [ "history"; "untrusted_content"; "next_before_revision" ] in
  match Addon_records.Json.repeated (reserved @ List.map fst (fields @ extra)) with
  | Some _ -> Error "duplicate field in script details"
  | None ->
    let render ~continued rows =
      let before = match continued with None -> cursor | Some (revision, _) -> Some revision in
      let next = match before with
        | None -> []
        | Some n -> [ "next_before_revision", `Int n ] in
      `Assoc (fields @ [ "history", `List (List.map snd rows); "untrusted_content", `Bool true ] @ next @ extra) in
    Ok (Command.prefix ~fits ~render history)

let inspect db station context ~installation ~actor ~fits form =
  let* () = match form.event with
    | None -> Presenters.require_participant station ~by:actor
    | Some _ -> Ok () in
  let* () = match form.channel with
    | Some id when not (List.exists (fun (ch : Config.channel) -> String.equal ch.id id) station.channels) ->
      Command.refused "unknown_channel" "Unknown radio channel"
    | None | Some _ -> Ok () in
  let single ~invitation (kept : Script.kept) =
    if Option.fold ~none:false ~some:(fun id -> id <> kept.script.sc_id) form.script then stale ()
    else if Option.fold ~none:false ~some:(fun id -> id <> kept.channel) form.channel then
      Command.refused "invalid_input" "Script belongs to another channel"
    else
      let* page = history db form ~invitation kept in
      let invited = invitation && not (Laws.on_shelf actor kept.script) in
      Command.failed (detail db context ~actor ~invited ~fits form kept page) in
  match form.event, actor, form.script with
  | Some event, Some actor, _ ->
    let* kept, kind = delivered db station context.inputs ~installation ~actor ~delivery:event in
    single ~invitation:(kind = Laws.Invitation) kept
  | Some _, None, _ -> stale ()
  | None, _, Some id ->
    let* kept = by_id db ~actor id in
    single ~invitation:false kept
  | None, _, None -> Command.failed (ordinary db context.inputs ~actor form)

let read db ~load ~installation ~actor ~fits form =
  Command.read db (fun reading ->
    let* station, context = load reading in
    let* result = inspect reading station context ~installation ~actor ~fits form in
    if fits result then Ok result
    else Command.refused "response_too_large" "Choose a shorter page of the script history")

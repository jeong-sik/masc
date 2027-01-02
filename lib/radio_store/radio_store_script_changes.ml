module Command = Radio_store_command
module Copy = Radio_store_copy
module Fields = Radio_store_fields
module Form = Radio_store_script_form
module Introduction = Radio_store_introduction
module Laws = Radio_scripts_laws
module Script = Radio_store_script
module Track = Radio_station.Track

open Result.Syntax

type request = {
  target : Form.target;
  words : string;
  listen_for : string option;
  note : string option;
  music : bool option;
  replacement : Track.t option;
  references : Form.references;
  reflection : Copy.reflection option;
  drop_invitation : bool;
  drop_track : bool;
  drop_listen_for : bool;
}

let field read key value = Result.bind (Fields.as_text key value) read

let parse fields =
  let* () = Fields.only
      [ "script_id"; "revision"; "text"; "consent"; "listen_for"; "break_note"; "allow_station_music";
        "replacement_track_id"; "drop_invitation"; "drop_track"; "drop_listen_for"; "panel_report";
        "script_sources"; "self_review" ]
      fields in
  let choice = Form.optional Fields.as_choice fields in
  let flag key = Result.map (Option.value ~default:false) (choice key) in
  let* target = Form.target fields in
  let* consent = Fields.need Fields.as_choice "consent" fields in
  if not consent then Error "Give consent for the revised wording"
  else
    let* words = Fields.need Fields.as_text "text" fields in
    let* listen_for = Form.optional (field Form.listening_cue) fields "listen_for" in
    let* note = Form.optional (field Form.private_note) fields "break_note" in
    let* music = choice "allow_station_music" in
    let* replacement = Form.optional (field Track.of_string) fields "replacement_track_id" in
    let* references = Form.references fields in
    let* reflection = Form.optional (Fields.as_object Form.reflection) fields "self_review" in
    let* drop_invitation = flag "drop_invitation" in
    let* drop_track = flag "drop_track" in
    let+ drop_listen_for = flag "drop_listen_for" in
    { target; words; listen_for; note; music; replacement; references; reflection;
      drop_invitation; drop_track; drop_listen_for }

let request args =
  match Fields.as_object parse "radio_script_revise" args with
  | Ok req -> Ok req
  | Error reason -> Command.refused "invalid_input" reason

let target req = req.target

type context = {
  today : Radio_store_date.t;
  requires_choice : bool;
  choose : prior:Copy.recording -> Track.t -> (Copy.recording, Command.trouble) result;
  origin : Copy.song -> (Copy.offer option, string) result;
  heard : string -> (bool, string) result;
  answer : Copy.answer -> (string list * string option, Command.trouble) result;
}

let invalid reason = Command.refused "invalid_input" reason

let checked = function Ok value -> Ok value | Error why -> invalid why

let words copy req =
  let* words = checked (Form.spoken copy req.words) in
  if Introduction.needs_label words then
    invalid "Write the artist and title out for the microphone"
  else Ok words

let adjust (kept : Script.kept) req =
  let copy = kept.version.copy in
  let song = Option.is_some (Copy.song copy) and asked = Option.is_some (Copy.request copy) in
  let replacement = Option.is_some req.replacement in
  match kept.script.sc_decision with
  | None when Laws.unjudged kept.script ->
    (* The author can change the words or withdraw their own pick. Only
       an actual reselect verdict permits a different recording. *)
    if replacement then invalid "A replacement needs a reselect decision"
    else if not req.drop_track then Ok Laws.Keep_music
    else if Laws.other_song_possible song asked then Ok Laws.Drop_music
    else invalid "Only the presenter's own song can be dropped"
  | None -> invalid "A revision needs the editor's decision"
  | Some decision ->
    match Laws.adjust song asked req.drop_track replacement decision with
    | Refuse_music -> invalid "Keep the listener's selection and follow the editor's request for a rewrite or new song"
    | (Keep_music | Drop_music | New_music) as change -> Ok change

let inherit_if_omitted fresh previous = match fresh with Some _ -> fresh | None -> previous

let cue req song =
  if not req.drop_listen_for then Ok (inherit_if_omitted req.listen_for song)
  else if Option.is_some req.listen_for || Option.is_none song then
    invalid "Remove only an existing listening cue and omit listen_for"
  else Ok None

let without_song req =
  if Option.is_some req.listen_for || req.music = Some true then
    invalid "Listening cues and alternatives require a song"
  else Ok None

let new_selection (ctx : context) req (song : Copy.song) ~changed =
  match req.replacement, req.note with
  | Some chosen, Some _ when changed ->
    if ctx.requires_choice && Option.is_none req.music then
      Command.refused "station_music_choice_required" "Say whether the station may substitute a recording"
    else
      let* recording = ctx.choose ~prior:song.recording chosen in
      if recording.track <> chosen || recording.track = song.recording.track then
        invalid "Select another recording from the verified catalogue"
      else
        Ok { Copy.recording; listen_for = req.listen_for; station_music = req.music; offer = None }
  | Some _, _ | None, _ -> invalid "Reselection needs a new song, introduction and private break_note"

let selection ctx req (change : Laws.adjustment) copy ~changed =
  let prior = Copy.song copy in
  let* listen_for = cue req (Option.bind prior (fun (s : Copy.song) -> s.listen_for)) in
  match change, prior with
  | Keep_music, None | Drop_music, Some _ -> without_song req
  | (Keep_music | New_music), Some song ->
    let* next =
      if change = New_music then new_selection ctx req song ~changed
      else
        let requested = Option.is_some (Copy.request copy) in
        if requested && req.music = Some true then invalid "The listener has chosen the recording"
        else
          let station_music =
            if requested then song.station_music else inherit_if_omitted req.music song.station_music in
          Ok { song with station_music; listen_for } in
    let+ offer = Command.failed (ctx.origin next) in
    Some { next with offer }
  | (Drop_music | New_music), None | Refuse_music, _ -> invalid "The draft has no song to change"

(* The reason for a song stays with the revision that had it. *)
let note req (change : Laws.adjustment) copy =
  match change with
  | Keep_music -> inherit_if_omitted req.note (Copy.note copy)
  | Drop_music | New_music | Refuse_music -> req.note

let stale () = Command.refused "stale_self_review" "Choose your own current completed line"

(* What the author leaves out stays as it was. *)
let references ~today (prior : Copy.presenter) (given : Form.references) =
  let by source = checked (Form.by ~today source) in
  let* report = match given.report, prior.report with
    | None, kept -> Ok kept
    | Some _, None -> invalid "Only a sourced opening can revise its panel report"
    | Some fresh, Some _ -> Result.map Option.some (by fresh) in
  let+ sources = match given.checked with
    | None -> Ok prior.checked
    | Some fresh -> Masc_result_list.map by fresh in
  report, sources

let presenter (ctx : context) req change (prior : Copy.presenter) reflection ~words ~note ~song =
  let* report, sources = references ~today:ctx.today prior req.references in
  let* invites =
    if not req.drop_invitation then Ok prior.invites
    else if Option.is_none prior.invites then invalid "The draft has no guest invitation to remove"
    else Ok None in
  let+ reflection = match req.reflection with
    | None -> Ok (if Laws.keep_observation req.drop_invitation change then reflection else None)
    | Some own ->
      let* heard = Command.failed (ctx.heard own.heard) in
      if heard then Ok (Some own) else stale () in
  let about = { prior with song; report; checked = sources; invites; repeats = None } in
  Copy.Presents { words; reflection; note; about }

let guest ctx req (prior : Copy.answer) reflection ~words ~note =
  let* () = match prior.aside with
    | None -> Ok ()
    | Some aside ->
      let* phrase = checked (Form.aside ~words aside) in
      if String.equal phrase.says aside.says then Ok ()
      else invalid "The aside must still fit the revised reply" in
  let* more, latest = ctx.answer prior in
  let fresh (own : Copy.reflection) = Option.equal String.equal latest (Some own.heard) in
  let+ reflection = match req.reflection with
    | Some own -> if fresh own then Ok (Some own) else stale ()
    | None -> Ok (Option.bind reflection (fun own -> if fresh own then Some own else None)) in
  let append ids id = if List.mem id ids then ids else id :: ids in
  let sources = List.rev (List.fold_left append (List.rev prior.sources) more) in
  Copy.Answers { words = Some words; reflection; note; about = { prior with sources } }

(* No editorial credit, private source newly visible to the writer, or
   disappearance of an old observation can itself justify another turn. *)
let revise ctx (kept : Script.kept) req =
  let copy = kept.version.copy in
  let* changed = adjust kept req in
  let* words = words copy req in
  let changed_words = not (Option.equal String.equal (Copy.words copy) (Some words)) in
  let* song = selection ctx req changed copy ~changed:changed_words in
  let note = note req changed copy in
  let* revised = match copy with
    | Presents { about; reflection; _ } -> presenter ctx req changed about reflection ~words ~note ~song
    | (Answers _ | Reads _) when req.drop_invitation || Form.supplied req.references ->
      invalid "Guest invitations and private references belong to the presenter"
    | Answers { words = None; _ } -> invalid "The guest withdrew the answer"
    | Answers { about; reflection; words = Some _ } -> guest ctx req about reflection ~words ~note
    | Reads { story; _ } ->
      if Option.is_some req.reflection then invalid "A bulletin cannot carry a personal review"
      else Ok (Copy.Reads { words; note; story }) in
  let editing = function
    | Copy.Presents { about; reflection; _ } ->
      let music = Option.map (fun (s : Copy.song) -> s.recording, s.listen_for, s.station_music) about.song in
      music, about.invites, (about.report, about.checked), reflection
    | Answers { reflection; _ } -> None, None, (None, []), reflection
    | Reads _ -> None, None, (None, []), None in
  let comparable version =
    let music, invitation, cited, own = editing version in
    music, invitation, cited, Copy.note version, (if Option.is_some req.reflection then own else None) in
  if changed_words || comparable copy <> comparable revised then Ok revised
  else invalid "Change the wording or editorial choices before resubmitting"

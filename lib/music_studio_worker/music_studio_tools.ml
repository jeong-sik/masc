module Laws = Studio_arrangement_laws
module Request = Music_studio_request
module Shape = Argument_shape
module S = Mcp_protocol.Mcp_types
open Shape

let observe = "lane_observe"
let operator = "lane_operator"

type question = (string * Yojson.Safe.t) list

type keepers =
  | Songs_shared_with_me of int
  | In_a_song of string * in_a_song

and in_a_song =
  | Play of question
  | Read_request of string * question
  | Hand_in of string * Request.phrase

type export = { name : string; does : Laws.doing; says : string; takes : keepers Shape.t }

type musicians =
  | Studio of question
  | New_request of Request.selection
  | Look_at_request of Music_studio_arrangements.key
  | Save_phrase of Music_studio_arrangements.key
  | Let_go of Music_studio_arrangements.key
  | Requests_of of string * int
  | Note_diagnostic of Music_studio_diagnostics.entry
  | Diagnostics
  | Keepers_of of string * int
  | Share of { project : string; keeper : string; shared : bool }

let project = need "project_id" text
let request_id = need "request_id" Request.name

(* Fields that go on to the music programs as they were sent. *)
let sent key shape = let+ _ = need key shape in ()
let optional key shape = let+ _ = may key shape in ()
let ( &+ ) one other = let+ () = one and+ () = other in ()

let asks kind fields =
  let+ (), given = as_sent fields in
  ("kind", `String kind) :: given

let from_row = let+ row = may "offset" count in Option.value row ~default:0

let notes_of_range = sent "start_tick" count &+ sent "end_tick" count
let audio_edit =
  sent "revision" text &+ sent "start_frame" count &+ sent "end_frame" count &+ sent "gain_db" number
  &+ sent "fade_in_frames" count &+ sent "fade_out_frames" count
let look = optional "offset" count &+ optional "track_offset" count

(* -- For Keepers. -- *)

let song kind fields =
  closed (
    let+ project, question = as_sent (let+ project = project and+ () = fields in project) in
    In_a_song (project, Play (("kind", `String kind) :: question)))

let of_track = sent "revision" text &+ sent "part_id" text

let phrase_to_add =
  that (function
      | Some _, None | None, Some _ -> Ok ()
      | Some _, Some _ | None, None -> Error "Choose either an existing part_id or a new_part")
    (let+ () = sent "revision" text and+ part = may "part_id" text and+ new_part = may "new_part" Request.part
     and+ () = sent "notes" Request.notes in part, new_part)

let export name does says takes = { name; does; says; takes }

let exports = [
  export "music_projects" Laws.Only_reads
    "List Studio project IDs shared with you. Use music_inspect for titles, tracks and revisions."
    (closed (let+ row = from_row in Songs_shared_with_me row));
  export "music_inspect" Laws.Only_reads
    "Open a shared Studio project to read its title, save revision, tracks with their IDs, instrument, level and pan, PPQ and \
     initial meter/tempo or WAV frame settings. An added drum part that names no instrument plays the file's kit. \
     file_program is there where a track of the file has been given another instrument than its own. \
     A Cubase project also lists its arrangement tracks under cubase.tracks, paged by track_offset."
    (song "inspect" look);
  export "music_read_events" Laws.Only_reads
    "Read one Cubase track's events in project ticks at the inspected revision: audio events with clip, mute, \
     volume_db and fades in seconds, crossfade_from (the index in the same list of the earlier event it crossfades from), MIDI and audio parts, \
     and the events inside an audio part. Each has its layer: \
     of overlapping audio, the one on the highest layer sounds; a muted part counts as absent (null: unreadable). Take track_index \
     from inspect's cubase.tracks. Give start_tick and end_tick to read a range. Follow next_offset for more."
    (song "read_events"
       (sent "revision" text &+ sent "track_index" count &+ optional "start_tick" count &+ optional "end_tick" count
        &+ optional "offset" count));
  export "music_read_waveform" Laws.Only_reads
    "Read what one Cubase audio track plays over [start_tick,end_tick) at the inspected revision, as columns \
     evenly across the range, each with its tick and peak_db and rms_db (null where nothing sounds). Only the \
     top of overlapping events sounds, at its volume and fades, in Cubase's stacking order; a muted event on top \
     silences what lies under it, an audio part on top covers its whole window, and a muted part covers \
     nothing. Two crossfaded events both sound where they overlap: such a column adds their levels as if in \
     phase, an upper bound, and has crossfade true; a crossfade with a muted event, a third crossfaded event or an event \
     between the two is unread with status crossfade. A column that plays a file the host cannot read, or where an event's or part's layer could not \
     be read, is marked unread, and unread lists those files or parts and why, paged by \
     unread_offset. Status pending means the host is summarizing that file, one per read: read again. \
     An audio track the reader could not read in full, such as one holding an event it does not know, gives no levels: the read is refused. \
     Levels come from blocks of 1024 frames, about 21 ms at 48 kHz: a peak is placed at its frame, and the \
     RMS spreads a block evenly, so a column beside a loud block may show a little."
    (song "read_waveform"
       (let most_columns = 256 in
        sent "revision" text &+ sent "track_index" count &+ notes_of_range
        &+ sent "columns" (whole ~least:1 ~most:most_columns) &+ optional "unread_offset" count));
  export "music_read_notes" Laws.Only_reads
    "Read one track's notes in tick order at the inspected revision, each with its bar and beat, counted from 1. \
     Give start_tick and end_tick for the notes sounding in [start_tick,end_tick). timing gives the tempo and meter there \
     and each change, paged by timing_offset. Follow next_offset for more notes."
    (song "read_notes"
       (of_track &+ optional "start_tick" count &+ optional "end_tick" count &+ optional "offset" count
        &+ optional "timing_offset" count));
  export "music_add_phrase" Laws.May_change
    "Add MIDI notes in project ticks at the inspected revision. Supply exactly one of part_id or new_part (name plus either General MIDI program 0–127 or percussion:true for drums). For a Guitar Pro score use a new part. On conflict inspect again."
    (song "add_phrase" phrase_to_add);
  export "music_edit_notes" Laws.May_change
    "Change, add or remove notes of an editable track: the notes that start in [start_tick,end_tick) become exactly the ones you \
     give. Read that range with music_read_notes first, every page of it, and give back every note that should stay. One given back \
     at its tick and pitch stays the same note, also with another duration or velocity; one that you move or put on another pitch is \
     one taken away and one added. remove_count is how many notes this takes away: with any other number nothing is saved, and the \
     refusal says how many it would be. Notes outside the range stay. On conflict inspect and read again."
    (song "edit_notes" (of_track &+ notes_of_range &+ sent "notes" (many Request.note) &+ sent "remove_count" count));
  export "music_edit_track" Laws.May_change
    "Set how a track sounds at the inspected revision: its General MIDI program 0–127 (a kit number for percussion), \
     level 0–127 (100 is as loud as the file says) and pan 0–127 (0 left, 64 where the file says, 127 right). \
     A track of the file given its file_program plays as the file has it again. \
     name renames an added part. Give only what should change; music_inspect shows the present settings."
    (song "edit_track"
       (of_track &+ optional "name" Request.name &+ optional "program" Request.midi_byte
        &+ optional "level" Request.midi_byte &+ optional "pan" Request.midi_byte));
  export "music_remove_part" Laws.May_change
    "Remove an added part with its notes at the inspected revision. A track of the imported file cannot be removed; music_edit_notes can empty it."
    (song "remove_part" of_track);
  export "music_edit_audio" Laws.May_change
    "Set the edit of a shared WAV at its inspected revision. Frame range is [start_frame,end_frame); fades are in frames and gain in dB."
    (song "edit_audio" audio_edit);
  export "music_get_arrangement" Laws.Only_reads
    "Read the assigned range and instructions. source.notes are overlapping notes in project ticks; source.timing gives active tempo/meter and changes; source.bars gives Guitar Pro score bars in playback order. Page each via its next_offset using offset, timing_offset, or bars_offset respectively. \
     When the source is a Cubase audio track, source.events lists its events overlapping the range instead of notes; read its sound over the range with music_read_waveform and source.track.index. \
     With replace:true the phrase takes the place of the source's notes that start in the range, in the source's own sound; without it the phrase is a part of its own."
    (closed (
        let+ project = project
        and+ request = request_id
        and+ (), from = as_sent (optional "offset" count &+ optional "timing_offset" count &+ optional "bars_offset" count) in
        let from = List.filter (fun (key, _) -> not (List.mem key [ "project_id"; "request_id" ])) from in
        In_a_song (project, Read_request (request, from))));
  export "music_propose_arrangement" Laws.May_change
    "Submit a new MIDI part for audition. Supply absolute ticks wholly inside the assigned half-open range, and either a GM program or percussion:true for drums. \
     For a request with replace:true, hand in every note that the range should hold, those that stay as they are included, with percussion:true if its source is drums. This does not save the song."
    (closed (
        let+ project = project and+ request = request_id and+ phrase = Request.phrase in
        In_a_song (project, Hand_in (request, phrase)))) ]

(* -- For the musician. -- *)

let reads fields = let+ asked = fields in Laws.Only_reads, asked
let changes fields = let+ asked = fields in Laws.May_change, asked
let studio kind fields = let+ question = asks kind fields in Studio question

let key =
  let+ project = project and+ request = request_id in
  { Music_studio_arrangements.project; request }

let exact_name =
  that (fun name ->
      if Shape.blank_at_an_end name then Error "Use the exact Keeper name without surrounding whitespace"
      else Ok name)
    (need "keeper" Request.name)

let kinds = [
  "request_arrangement", changes (let+ asked = Request.selection in New_request asked);
  "get_arrangement", reads (let+ key = key in Look_at_request key);
  "apply_arrangement", changes (let+ key = key in Save_phrase key);
  "discard_arrangement", changes (let+ key = key in Let_go key);
  "list_arrangements", reads (let+ project = project and+ row = from_row in Requests_of (project, row));
  "list", reads (studio "list" (optional "offset" count));
  "inspect", reads (studio "inspect" (sent "project_id" text &+ look));
  "create", changes (studio "create" (sent "title" Request.name));
  "edit_audio", changes (studio "edit_audio" (sent "project_id" text &+ audio_edit));
  "add_note", changes (studio "add_note" (
      sent "project_id" text &+ of_track &+ sent "tick" count &+ sent "duration" (whole ~least:1 ~most:largest)
      &+ sent "pitch" Request.midi_byte &+ sent "velocity" Request.velocity));
  "record_diagnostic", changes (
    that (fun ((event, outcome), reason) ->
        Result.map (fun entry -> Note_diagnostic entry)
          (Music_studio_diagnostics.entry ~surface:"dashboard" ~event ~outcome ~reason))
      (let+ event = need "event" text and+ outcome = need "outcome" text and+ reason = need "reason" text in
       (event, outcome), reason));
  "list_diagnostics", reads (let+ () = nothing in Diagnostics);
  "project_keepers", reads (let+ project = project and+ row = from_row in Keepers_of (project, row));
  "set_keeper_access", changes (
    let+ project = project and+ keeper = exact_name and+ shared = need "enabled" flag in
    Share { project; keeper; shared }) ]

let action = closed (need "action" (by_kind kinds))

let observation =
  let sources = need "sources" nothing_in_it in
  closed (let+ () = need "binding" (closed sources) and+ () = sources in ())

let hinted read_only : S.tool_annotations =
  { title = None; read_only_hint = Some read_only; destructive_hint = None; idempotent_hint = None; open_world_hint = None }

let tool ?output_schema ?does name says input_schema : S.tool =
  let read_only = Option.map (function Laws.Only_reads -> true | Laws.May_change -> false) does in
  { name; description = Some says; input_schema; output_schema; title = None; icon = None; execution = None;
    annotations = Option.map hinted read_only }

let all =
  tool observe "Read the project count and recent Music Studio interaction diagnostics." (schema observation)
    ~does:Laws.Only_reads ~output_schema:Addon_worker.output_schema
  :: tool operator "Manage Music Studio projects, note and WAV edits, and per-project Keeper access." (schema action)
  :: tool Lane_addon_call_context.tool_name "Invoke a Music Studio tool with the principal admitted by the host."
    Lane_addon_call_context.input_schema
  :: List.map (fun { name; does; says; takes } -> tool name says (schema takes) ~does) exports

(* The part of radio-store-driver that addons/tests/test_radio_scripts_in_ocaml.py
   asks. *)

module Ask = Radio_store.Ask
module Copy = Radio_store.Copy
module Database = Radio_store.Database
module Laws = Radio_scripts_laws
module Piece = Radio_store.Piece
module Script = Radio_store.Script

open Result.Syntax
let nothing = Radio_shift_requests.nothing
let or_nothing = Radio_shift_requests.or_nothing
let or_null = Radio_shift_requests.or_null
let instant_or_nothing = Radio_shift_requests.instant_or_nothing
let turn_or_nothing = Radio_panel_requests.turn_or_nothing
let written = Radio_shift_requests.written
let yes = Radio_listener_requests.yes

let review ({ by; decision; feedback; suggestion; decided_at } : Script.review) =
  `List
    [ written by; written (Script.decision_to_string decision); or_null written feedback;
      or_null written suggestion; `Float decided_at ]

let version ({ revision; copy; submitted_at; event; beside; review = reviewed } : Script.version) =
  `Assoc
    [ "revision", `Int revision; "copy", Copy.to_json copy; "submitted", `Float submitted_at;
      "event", or_null written event; "beside", or_null written beside; "review", or_null review reviewed ]

let piece_id (piece : Piece.kept) = written piece.piece.pc_id

let script (kept : Script.kept) =
  `Assoc
    [ "id", written kept.script.sc_id; "channel", written kept.channel; "author", written kept.script.sc_author;
      "programme", written kept.script.sc_programme; "state", written (Script.state_to_string kept.script.sc_state);
      "context", `Assoc kept.context; "reason", or_null written kept.reason; "first", `Float kept.first_at;
      "version", version kept.version; "voice", or_null piece_id kept.voice; "song", or_null piece_id kept.song ]

let id (kept : Script.kept) = written kept.script.sc_id
let ids scripts = `List (List.map id scripts)
let sorted names = `List (List.map written (List.sort_uniq String.compare names))

let delivery = function
  | Laws.Sending -> "pending"
  | Laws.Arrived -> "retained"
  | Laws.Undeliverable -> "failed"
  | Laws.Called_back -> "withdrawn"

let sent ({ signal; delivery = state } : Script.sent) = `List [ written signal.id; written (delivery state) ]

let looked db (kept : Script.kept) =
  let* readable = Script.for_the_editor db kept in
  let* message = Script.last_message db kept.script.sc_id in
  Ok (`Assoc [ "script", script kept; "readable", `Bool readable; "message", or_null sent message ])

let context = function
  | `Assoc fields -> Ok fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error "a programme is an object"

let verdict copy : Yojson.Safe.t list -> (Script.verdict, string) result = function
  | [ `String "accepts"; feedback; `Bool verified ] ->
    let* feedback = or_nothing feedback in
    if Radio_store.Script_review.source_checked copy ~decision:Laws.Approve ~verified ~feedback
    then Ok (Script.Accepts { feedback })
    else Error "missing or misplaced source check"
  | [ `String "wants"; `Bool other_song; `String feedback; suggestion ] ->
    Result.map (fun suggestion -> Script.Wants_changes { other_song; feedback; suggestion }) (or_nothing suggestion)
  | _ -> Error "not a verdict"

let scope : Yojson.Safe.t list -> (Script.scope, string) result = function
  | [ `String "since"; `Float start ] -> Ok (Script.Since start)
  | [ `String "in"; `String thread ] -> Ok (Script.In_thread thread)
  | _ -> Error "neither since an instant nor in a conversation"

(* The offers are written as they are in a script. *)
let offer : Yojson.Safe.t -> (Copy.offer option, string) result = function
  | `Null -> Ok None
  | (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _) as value ->
    Result.map Option.some (Copy.offer_of_json value)

(* As the station records an accepted script and puts it in the queue. *)
let recorded db id ~revision ~voice ~song ~offered ~at =
  let* () = match offered with
    | `Bool _ -> Ok ()
    | (`Assoc _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) as value ->
      Result.bind (offer value) (Script.credit db id) in
  let* kept = Script.queue db id ~revision ~voice ?song () in
  Script.tell_the_author db kept ~queued:true ~at

let decided db id ~revision verdict ~by ~event ~at =
  let* kept = Script.decide db id ~revision verdict ~by ~event ~at in
  match verdict with
  | Script.Accepts _ -> Ok ()
  | Script.Wants_changes _ -> Script.tell_the_author db kept ~queued:false ~at

let known db id = Result.bind (Script.find db id) (Option.to_result ~none:"no such script")

let requests_kept db ~channel ~request ~open_only ~since ~stand_in =
  let* kept = Script.requests_kept db ~channel ?request () in
  let counts (kept : Script.kept) =
    ((not open_only) || Laws.outstanding kept.script)
    && Option.fold ~none:true ~some:(fun since -> kept.first_at >= since) since
    && not (stand_in && Laws.to_record kept.script) in
  Ok (sorted (List.filter_map (fun (kept : Script.kept) -> Copy.request kept.version.copy) (List.filter counts kept)))

let song_of (kept : Script.kept) =
  Option.map (fun (song : Copy.song) -> Radio_station.Track.to_string song.recording.track)
    (Copy.song kept.version.copy)

let invitation (({ guest; question = _ } : Copy.invitation), piece) = `List [ written guest; piece_id piece ]

let advice ({ about; said; feedback } : Script.advice) =
  `List [ piece_id about; written said; or_null written feedback ]

let correction ({ of_; revision; was_said; advised } : Script.correction) =
  `List [ written of_; `Int revision; written was_said; written advised ]

let opening ({ heard; report } : Script.opening) =
  `List [ `Bool heard; or_null (fun report -> Copy.report_to_json report) report ]

let change db act = Database.transaction db act

let act db : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
  | `List [ `String "script"; `String id; `String channel; `String author; `String programme; written_for; copy;
            `Float at ] ->
    let* context = context written_for in
    let* copy = Copy.of_json copy in
    Result.map script (change db (fun db -> Script.add db ~id ~channel ~author ~programme ~context copy ~at))
  | `List [ `String "rewrite"; `String id; `Int revision; copy; `Float at ] ->
    let* copy = Copy.of_json copy in
    Result.map script (change db (fun db -> Script.revise db id ~revision copy ~at))
  | `List [ `String "verdict"; `String id; `Int revision; `List said; `String by; `String event; `Float at ] ->
    nothing (change db (fun db ->
      let* kept = known (Database.reading db) id in
      let* verdict = verdict kept.version.copy said in
      decided db id ~revision verdict ~by ~event ~at))
  | `List [ `String "recorded"; `String id; `Int revision; `String voice; song; offered; `Float at ] ->
    let* song = or_nothing song in
    nothing (change db (fun db -> recorded db id ~revision ~voice ~song ~offered ~at))
  | `List [ `String "give up"; `String id; `String reason; `Float at ] ->
    yes (change db (fun db -> Script.withdraw db id ~reason ~at))
  | `List [ `String "stop scripts"; `String channel; `String reason; `Float at ] ->
    nothing (change db (fun db -> Script.withdraw_channel db ~channel ~reason ~at))
  | `List [ `String "to the editor"; `String id; `String installation; instead_of; `Float at ] ->
    let* instead_of = or_nothing instead_of in
    Result.map written
      (change db (fun db ->
           let* kept = known (Database.reading db) id in
           Script.invite_the_editor db ~installation kept ?instead_of ~at ()))
  | `List [ `String "again to the editor"; `String id; `String installation; `Int revision; `String message;
            `Float at ] ->
    nothing
      (change db (fun db ->
           Result.map (ignore : string -> unit) (Script.invite_again db ~installation id ~revision ~message ~at)))
  | `List [ `String "script now"; `String id ] ->
    let* kept = Script.find db id in
    (match kept with
     | None -> Ok `Null
     | Some kept -> looked db kept)
  | `List [ `String "may still help"; `String id; `Float until ] -> yes (Script.may_still_help db id ~until)
  | `List [ `String "outstanding"; channel; programme; author ] ->
    let* channel = or_nothing channel in
    let* programme = or_nothing programme in
    let* author = or_nothing author in
    let* there = Script.outstanding db ?channel ?programme ?author () in
    Ok (`List [ ids there; ids (List.filter Script.is_presenters there) ])
  | `List [ `String "queued song"; `String channel; `Bool station_songs; `Bool for_request ] ->
    Result.map (fun queued -> `Bool queued) (Script.queued_song db ~channel ~station_songs ~for_request)
  | `List [ `String "line"; `String programme ] -> Result.map ids (Script.in_line db ~programme ())
  | `List [ `String "script channels" ] -> Result.map sorted (Script.channels db)
  | `List [ `String "to record"; `String channel ] -> Result.map ids (Script.to_record db ~channel)
  | `List [ `String "recording status"; `String id ] ->
    Database.snapshot db (fun db ->
      let* row = Script.find db id in
      match row with
      | None -> Error "Missing script"
      | Some kept ->
        let+ status = Radio_store.Script_verdict.recording_status db kept in
        match status with
        | Authorized _ -> `String "authorized"
        | Pending _ -> `String "pending"
        | Invalid -> `String "invalid"
        | Not_approved -> `String "not_approved")
  | `List [ `String "latest words"; `String channel; `String author ] ->
    Result.map (or_null id) (Script.latest_words db ~channel ~author)
  | `List [ `String "versions"; `String id; before; `Int most ] ->
    let* before = turn_or_nothing before in
    Result.map (fun there -> `List (List.map version there)) (Script.versions db id ?before ~most ())
  | `List [ `String "all scripts"; channel; author; before; `Int most ] ->
    let* channel = or_nothing channel in
    let* author = or_nothing author in
    let* before = or_nothing before in
    Result.map ids (Script.all db ?channel ?author ?before ~most ())
  | `List [ `String "songs kept"; `String channel ] ->
    Result.map (fun kept -> sorted (List.filter_map song_of kept)) (Script.songs_kept db ~channel)
  | `List [ `String "requests kept"; `String channel; request; `Bool open_only; since; `Bool stand_in ] ->
    let* request = or_nothing request in
    let* since = instant_or_nothing since in
    requests_kept db ~channel ~request ~open_only ~since ~stand_in
  | `List [ `String "next song kept"; `String channel; but; `Bool stand_in; `Bool for_request ] ->
    let* but = or_nothing but in
    yes (Script.next_song_kept db ~channel ?but ~stand_in ~for_request ())
  | `List [ `String "script of story"; `String story ] -> Result.map (or_null id) (Script.of_story db story)
  | `List [ `String "script of piece"; `String piece ] ->
    let* kept = Script.of_piece db piece in
    let* follows = Script.follows_a_song db piece in
    Ok (`List [ or_null id kept; `Bool follows ])
  | `List [ `String "questions waiting" ] ->
    Result.map (fun there -> `List (List.map invitation there)) (Script.invitations db)
  | `List [ `String "news waits"; `String channel; reader ] ->
    let* reader = or_nothing reader in
    let* any = Script.news_waits db ~channel in
    let* only = Script.only_news_waits db ~channel ?reader () in
    Ok (`List [ `Bool any; `Bool only ])
  | `List [ `String "brought"; `String event ] -> Result.map (or_null id) (Script.brought_to_the_editor db ~event)
  | `List [ `String "brought back"; `String installation; `String event; `String author ] ->
    Result.map (or_null id) (Script.brought_back db ~installation ~event ~author)
  | `List [ `String "first question"; `String channel; `String thread ] ->
    Result.map (or_null opening) (Script.opening db ~channel ~thread)
  | `List [ `String "was accepted"; `String ask; `String piece ] ->
    let* ask = Result.bind (Ask.find db ask) (Option.to_result ~none:"no such question") in
    let* piece = Result.bind (Piece.find db piece) (Option.to_result ~none:"no such piece") in
    yes (Script.was_accepted db ask piece)
  | `List [ `String "last answer"; `String ask; `String reader; `Float now ] ->
    let* ask = Result.bind (Ask.find db ask) (Option.to_result ~none:"no such question") in
    Result.map (or_null advice) (Script.last_answer db ask ~reader ~now)
  | `List [ `String "correction"; `String channel; `String author; `String programme; `List within; `Float now ] ->
    let* scope = scope within in
    Result.map (or_null correction) (Script.last_correction db ~channel ~author ~programme scope ~now)
  | request -> Radio_news_requests.act db request

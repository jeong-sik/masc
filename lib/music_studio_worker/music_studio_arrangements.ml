module Laws = Studio_arrangement_laws
module Pages = Music_studio_pages
module Reply = Music_studio_reply
module Request = Music_studio_request
module Store = Music_studio_store

open Result.Syntax

type t = {
  path : string;
  a_keeper_can_read : Pages.t -> bool;
  ask : (string * Yojson.Safe.t) list -> Reply.heard;
}

let create ~beside ~a_keeper_can_read ~ask =
  { path = Filename.concat (Filename.concat (Filename.dirname beside) "keeper-arrangements") "requests.sqlite3";
    a_keeper_can_read; ask }

type key = { project : string; request : string }

(* [part_id] is the id that the phrase gets in the song. It is made with the
   request, so a save that is asked for again finds the first one. *)
type held = { part_id : string; kept : Request.t }

(* -- The records. -- *)

let tables = [
  "CREATE TABLE IF NOT EXISTS requests (seq INTEGER PRIMARY KEY, project TEXT NOT NULL, id TEXT NOT NULL, \
   draft_part_id TEXT NOT NULL, document TEXT NOT NULL, UNIQUE(project, id))";
  "CREATE TABLE IF NOT EXISTS applying (draft_part_id TEXT PRIMARY KEY, attempt TEXT NOT NULL) WITHOUT ROWID" ]

let new_id () = Uuidm.(to_string (v4_gen (Random.State.make_self_init ()) ()))

let find db key =
  let* found = Store.rows db "SELECT draft_part_id, document FROM requests WHERE project = ? AND id = ?"
      [ Store.text key.project; Store.text key.request ] (fun row ->
        let* part_id = Store.text_at row 0 in
        let* kept = Result.bind (Store.text_at row 1) Request.of_text in
        Ok { part_id; kept }) in
  match found with
  | [] -> Ok None
  | _ :: _ -> Result.map Option.some (Store.only found)

let keep db key { part_id; kept } =
  Result.map (fun (_ : int) -> ())
    (Store.change db "INSERT INTO requests(project, id, draft_part_id, document) VALUES (?, ?, ?, ?) \
                      ON CONFLICT(project, id) DO UPDATE SET document = excluded.document"
       [ Store.text key.project; Store.text key.request; Store.text part_id;
         Store.text (Yojson.Safe.to_string (`Assoc (Request.fields kept))) ])

(* A save that was cut off left its claim. A later one takes its place. *)
let claim db part_id =
  let mine = new_id () in
  let* (_ : int) = Store.change db "INSERT OR REPLACE INTO applying(draft_part_id, attempt) VALUES (?, ?)"
      [ Store.text part_id; Store.text mine ] in
  Ok mine

let still_mine db mine =
  Result.map (fun taken -> taken = 1) (Store.change db "DELETE FROM applying WHERE attempt = ?" [ Store.text mine ])

let looked_at held = Option.map (fun { kept; part_id = _ } -> kept.Request.asked, kept.Request.now) held

(* -- What is said. -- *)

let shown kept = List.map (fun (key, value) -> key, Pages.Value value) (Request.fields kept)
let told kept = Reply.Did (Pages.Object (shown kept))

let refusal : Laws.refusal -> Reply.heard = function
  | Another_selection -> Reply.did_not Conflict "This request ID already belongs to another selection"
  | Nothing_selected -> Reply.did_not Invalid "Select a nonempty tick range"
  | Nothing_there -> Reply.did_not Missing "Arrangement request not found"
  | Not_asked_of_you -> Reply.did_not Forbidden "This arrangement is not assigned to you"
  | No_longer_waiting -> Reply.did_not Conflict "This request is no longer awaiting a proposal"
  | Outside_the_range -> Reply.did_not Invalid "Every note must fit inside the selected tick range"
  | On_its_way -> Reply.did_not Conflict "This proposal already entered application. Check its result."
  | Nothing_to_save -> Reply.did_not Conflict "Only a submitted phrase can be applied"

let store_trouble (_ : string) =
  Reply.No_word { code = Unavailable; message = "Read the arrangement before retrying. Its store is unavailable." }

(* -- What the music programs are asked. -- *)

let source_question (asked : Request.selection) more =
  [ "kind", `String "arrangement_source"; "project_id", `String asked.project_id;
    "revision", `String asked.expected_revision ]
  @ Request.source_fields asked @ Request.range_fields asked @ more

let phrase_question kind { part_id; kept } what =
  [ "kind", `String kind; "project_id", `String kept.asked.project_id; "revision", `String kept.asked.expected_revision;
    "draft_part_id", `String part_id ] @ Request.phrase_fields what

let with_source kept source = Pages.Object (shown kept @ [ "source", source ])

let answered = function
  | Reply.Did result -> Ok result
  | Did_not _ | Unsure _ | No_word _ as heard -> Error (Reply.only_asked heard)

(* What must hold before a request or a phrase is kept: the song takes the
   phrase, in the place of the bars that it was asked for if it was, and its
   Keeper can read the request together with every row of its source. *)
let checked requests ({ kept; part_id = _ } as held) =
  let* channel = match kept.now with
    | Laws.Proposed what ->
      let* result = answered (requests.ask (phrase_question "validate_phrase" held what
                                            @ Request.replaced_fields kept.asked)) in
      (match Pages.field "channel" result with
       | Some (`Int channel) -> Ok (Some channel)
       | Some _ | None -> Error (Reply.did_not Unavailable "The Music Studio companion named no channel"))
    | Laws.Requested | Applying _ | Applied _ | Let_go _ -> Ok kept.channel in
  let kept = { kept with Request.channel } in
  let* source = answered (requests.ask (source_question kept.asked [ "check_windows", `Bool true ])) in
  if requests.a_keeper_can_read (with_source kept source) then Ok { held with kept }
  else Error (Reply.did_not Invalid "Arrangement and source exceed the Keeper reply size")

(* -- One step of a request. -- *)

type next =
  | Answer of Reply.heard
  | Save of { mine : string; which : Laws.turn }

(* [asked] is the selection of a new request. *)
let step requests key ?asked choose =
  let result = Store.write requests.path ~tables (fun db ->
      let* held = find db key in
      let subject = match held, asked with
        | Some _, _ -> held
        | None, Some asked ->
          Some { part_id = new_id (); kept = { Request.asked; now = Laws.Requested; channel = None } }
        | None, None -> None in
      let now_with held now = { held with kept = { held.kept with Request.now = now } } in
      let done_ held =
        let* () = keep db key held in
        Ok (Answer (told held.kept)) in
      match choose (looked_at held), subject with
      | Laws.Refuse why, _ -> Ok (Answer (refusal why))
      | (Laws.Say | Keep _ | Keep_once_checked _ | Set_out _), None -> Ok (Answer (refusal Laws.Nothing_there))
      | Laws.Say, Some held -> Ok (Answer (told held.kept))
      | Laws.Keep now, Some held -> done_ (now_with held now)
      | Laws.Keep_once_checked now, Some held ->
        (match checked requests (now_with held now) with
         | Ok held -> done_ held
         | Error heard -> Ok (Answer heard))
      | Laws.Set_out (now, which), Some held ->
        let* () = keep db key (now_with held now) in
        let* mine = claim db held.part_id in
        Ok (Save { mine; which })) in
  match result with
  | Ok next -> next
  | Error problem -> Answer (store_trouble problem)

(* -- The save. -- *)

let not_known =
  { Reply.code = Unavailable; message = "Whether this phrase was saved is not known yet. Apply it again to find out." }

let send requests held what =
  match requests.ask (phrase_question "apply_phrase" held what) with
  | Reply.Did result ->
    (match Pages.field "revision" result with
     | Some (`String revision) -> Laws.Saved_as revision, not_known
     | Some _ | None -> Laws.No_answer, not_known)
  | Did_not ({ code = Conflict; message = _ } as why) -> Laws.Can_never_be_saved, why
  | Did_not ({ code = Forbidden | Invalid | Missing | Unavailable | Named _; message = _ } as why) ->
    Laws.Was_not_saved, why
  | Unsure _ | No_word _ -> Laws.No_answer, not_known

(* No one else writes from the look at the claim until the end of the save is
   kept. *)
let finish requests key mine which =
  let result = Store.write requests.path ~tables (fun db ->
      let* mine = still_mine db mine in
      let* held = find db key in
      match held with
      | None -> Ok (refusal Laws.Nothing_there)
      | Some held ->
        (match Laws.go_ahead mine held.kept.now with
         | Laws.It_is_saved -> Ok (told held.kept)
         | Laws.It_may_be_saved -> Ok (Reply.Unsure not_known)
         | Laws.It_changed -> Ok (Reply.did_not Conflict "Arrangement state changed. Read it before retrying.")
         | Laws.Send what ->
           let said, why = send requests held what in
           let now, outcome = Laws.after_saving which what said in
           let kept = { held.kept with Request.now = now } in
           let* () = keep db key { held with kept } in
           Ok (match outcome with
               | Laws.Done -> told kept
               | Laws.Nothing_happened -> Reply.Did_not why
               | Laws.Nobody_knows -> Reply.Unsure not_known))) in
  match result with
  | Ok heard -> heard
  | Error problem -> store_trouble problem

let take requests key ?asked choose = match step requests key ?asked choose with
  | Answer heard -> heard
  | Save { mine; which } -> finish requests key mine which

let save requests key = take requests key Laws.save_it
let let_go requests key = take requests key Laws.let_it_go

let same_name = String.equal
let asked_of (asked : Request.selection) = asked.keeper

let request requests (asked : Request.selection) =
  take requests { project = asked.project_id; request = asked.request_id } ~asked (fun held ->
      Laws.new_request (fun (one : Request.selection) other -> one = other) Request.range held asked)

let hand_in requests ~keeper key what =
  take requests key (fun held ->
      Laws.hand_in (fun (one : Request.phrase) other -> one = other) same_name asked_of Request.range Request.lengths
        keeper held what)

(* -- Reading. -- *)

let reading requests act = Result.map_error store_trouble (Store.read requests.path act)

let looked_up requests key = Result.map Option.join (reading requests (fun db -> find db key))

let get requests key = match looked_up requests key with
  | Ok (Some held) -> told held.kept
  | Ok None -> refusal Laws.Nothing_there
  | Error heard -> heard

let source requests ~keeper key from = match looked_up requests key with
  | Error heard -> heard
  | Ok held ->
    (match Laws.keeper_reads same_name asked_of keeper (looked_at held), held with
     | Laws.Say, Some { kept; part_id = _ } ->
       (match kept.now with
        | Laws.Requested | Proposed _ ->
          (match requests.ask (source_question kept.asked from) with
           | Reply.Did source -> Reply.Did (with_source kept source)
           | Did_not _ | Unsure _ | No_word _ as heard -> heard)
        | Applying _ | Applied _ | Let_go _ -> told kept)
     | Laws.Refuse why, _ -> refusal why
     | (Laws.Say | Keep _ | Keep_once_checked _ | Set_out _), _ -> refusal Laws.Not_asked_of_you)

let list requests ~project ~offset =
  let page rows total = Reply.Did (Pages.Window { rows; offset; total }) in
  let found = reading requests (fun db ->
      let* counted = Store.rows db "SELECT COUNT(*) FROM requests WHERE project = ?" [ Store.text project ]
          (fun row -> Store.number_at row 0) in
      let* total = Store.only counted in
      let* rows = Store.rows db "SELECT document FROM requests WHERE project = ? ORDER BY seq DESC LIMIT ? OFFSET ?"
          [ Store.text project; Store.number Pages.rows_per_page; Store.number offset ] (fun row ->
            let* kept = Result.bind (Store.text_at row 0) Request.of_text in
            Ok (`Assoc (List.filter (fun (key, _) -> not (String.equal key "notes")) (Request.fields kept)))) in
      Ok (page rows total)) in
  match found with
  | Ok page_there -> Option.value page_there ~default:(page [] 0)
  | Error heard -> heard

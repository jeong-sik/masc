module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Json = Addon_records.Json
module Laws = Radio_news_laws
module Signal = Radio_store_signal
module Text = Radio_station.Text

open Result.Syntax

type feeds = (string * string list) list option

type source = {
  credit : Laws.credit;
  url : string;
  published_at : float;
  verified_at : float option;
}

type kept = {
  id : string;
  channel : string;
  kind : Laws.kind;
  author : string;
  title : string;
  body : string;
  spoken : string option;
  priority : int;
  state : Laws.state;
  handled_by : string option;
  piece : string option;
  created_at : float;
  updated_at : float;
  source : source option;
  others : Laws.credit list;
  replaces : string option;
  replaced_by : string option;
}

let kinds = Laws.[ Bulletin; Spot; Pitch; Schedule_note ]

let kind_to_string = function
  | Laws.Bulletin -> "bulletin"
  | Laws.Spot -> "spot"
  | Laws.Pitch -> "pitch"
  | Laws.Schedule_note -> "schedule_note"

let states = Laws.[ Pending; Approved; Queued; Aired; Dismissed; Expired ]

let state_to_string = function
  | Laws.Pending -> "pending"
  | Laws.Approved -> "approved"
  | Laws.Queued -> "queued"
  | Laws.Aired -> "aired"
  | Laws.Dismissed -> "dismissed"
  | Laws.Expired -> "expired"

(* -- Rows. -- *)

let named write values text =
  Option.to_result (List.find_opt (fun value -> String.equal (write value) text) values)
    ~none:(Printf.sprintf "%S is no word of the newsroom" text)

(* The source as the archive of a replaced story has it. *)
let archived text =
  let* value = Json.of_string text in
  let source source publisher url published_at until verified_at =
    Some { credit = { Laws.cr_source = source; cr_publisher = publisher; cr_until = Instant.parts until };
           url; published_at; verified_at } in
  match value with
  | `Assoc [ "source_id", `String id; "publisher", `String publisher; "url", `String url;
             "published_at", `Float published; "expires_at", `Float until; "verified_at", `Null ] ->
    Ok (source id publisher url published until None)
  | `Assoc [ "source_id", `String id; "publisher", `String publisher; "url", `String url;
             "published_at", `Float published; "expires_at", `Float until; "verified_at", `Float verified ] ->
    Ok (source id publisher url published until (Some verified))
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error "the archive of a story does not name its source"

let source_columns alias =
  [ "source_id"; "publisher"; "url"; "published_at"; "expires_at"; "verified_at" ]
  |> List.map (fun name -> alias ^ "." ^ name)
  |> String.concat ", "

let source_at row column =
  let* id = Db.text_or_null_at row column in
  match id with
  | None -> Ok None
  | Some cr_source ->
    let* cr_publisher = Db.text_at row (column + 1) in
    let* url = Db.text_at row (column + 2) in
    let* published_at = Db.real_at row (column + 3) in
    let* until = Db.real_at row (column + 4) in
    let* verified_at = Column.real_or_null_at row (column + 5) in
    Ok (Some { credit = { Laws.cr_source; cr_publisher; cr_until = Instant.parts until };
               url; published_at; verified_at })

let columns =
  "n.id, n.channel, n.kind, n.author, n.title, n.body, n.spoken_text, n.priority, n.status, n.handled_by, \
   n.aired_segment_id, n.created_at, n.updated_at, " ^
   source_columns "s" ^ ", c.source_json, c.superseded_by, p.item_id"

let read others row =
  let* id = Db.text_at row 0 in
  let* channel = Db.text_at row 1 in
  let* kind = Result.bind (Db.text_at row 2) (named kind_to_string kinds) in
  let* author = Db.text_at row 3 in
  let* title = Db.text_at row 4 in
  let* body = Db.text_at row 5 in
  let* spoken = Db.text_or_null_at row 6 in
  let* priority = Db.number_at row 7 in
  let* state = Result.bind (Db.text_at row 8) (named state_to_string states) in
  let* handled_by = Db.text_or_null_at row 9 in
  let* piece = Db.text_or_null_at row 10 in
  let* created_at = Db.real_at row 11 in
  let* updated_at = Db.real_at row 12 in
  let* archive = Db.text_or_null_at row 19 in
  let* source = Option.fold ~none:(source_at row 13) ~some:archived archive in
  let* replaced_by = Db.text_or_null_at row 20 in
  let* replaces = Db.text_or_null_at row 21 in
  Ok { id; channel; kind; author; title; body; spoken; priority; state; handled_by; piece; created_at; updated_at;
       source; others = others id source; replaces; replaced_by }

module Stories = Map.Make (String)

let member row =
  let* story = Db.text_at row 0 in
  let* cr_source = Db.text_at row 1 in
  let* cr_publisher = Db.text_at row 2 in
  let* until = Db.real_at row 3 in
  Ok (story, { Laws.cr_source; cr_publisher; cr_until = Instant.parts until })

let tables = "newsroom_items n LEFT JOIN news_sources s ON s.item_id = n.id"

(* The laws give the credit to the first of two feeds that last as long. *)
let found db where ?(order = "n.rowid") values =
  let* members =
    Database.rows db
      (Printf.sprintf
         "SELECT m.item_id, m.source_id, m.publisher, m.expires_at FROM news_feed_memberships m \
          WHERE m.item_id IN (SELECT n.id FROM %s WHERE %s) ORDER BY m.source_id" tables where) values member in
  let members = List.fold_right (fun (id, credit) -> Stories.add_to_list id credit) members Stories.empty in
  let others id source =
    let own credit = Option.fold source ~none:false ~some:(fun source -> Laws.same_feed source.credit credit) in
    List.filter (fun credit -> not (own credit)) (Option.value (Stories.find_opt id members) ~default:[]) in
  Database.rows db
    (Printf.sprintf
       "SELECT %s FROM %s LEFT JOIN news_corrections c ON c.item_id = n.id \
        LEFT JOIN news_corrections p ON p.superseded_by = n.id WHERE %s ORDER BY %s" columns tables where order)
    values (read others)

(* -- Questions. -- *)

let open_ = "n.status IN ('pending', 'approved', 'queued')"
let first stories = Result.map (fun stories -> List.nth_opt stories 0) stories
let find db id = first (found db "n.id = ?" [ Db.text id ])
let on_piece db piece = first (found db "n.aired_segment_id = ?" [ Db.text piece ])

let is_verified source = Option.is_some source.verified_at

(* Read the credits for a page at once. An association alone is enough
   for the newsroom credit, but cannot publish an unverified source. *)
let on_pieces db pieces =
  let heard { state; source; _ } = if Laws.aired state then Option.to_list source else [] in
  let* ids = Column.texts pieces in
  let+ stories = found db "n.aired_segment_id IN (SELECT value FROM json_each(?))" [ ids ] in
  List.filter_map (fun story ->
    Option.map (fun piece -> piece, List.find_opt is_verified (heard story)) story.piece) stories

let heard_source db piece =
  Result.map (List.find_map snd) (on_pieces db [ piece ])

let feeds_of feeds channel = Option.map (fun all -> Option.value (List.assoc_opt channel all) ~default:[]) feeds
let lasts = Instant.parts 7200.

let law kept =
  { Laws.st_kind = kept.kind; st_state = kept.state; st_created = Instant.parts kept.created_at;
    st_own = Option.map (fun source -> source.credit) kept.source; st_others = kept.others }

let now ~at ~feeds kept =
  let state, credit = Laws.seen lasts (Instant.parts at) (feeds_of feeds kept.channel) (law kept) in
  let source = Option.bind kept.source (fun source -> Option.map (fun credit -> { source with credit }) credit) in
  { kept with state; source }

(* Only a story that is open can look different from its record. *)
let list db ?channel ?kind ?state ~at ~feeds () =
  let written write value = Db.text_or_null (Option.map write value) in
  let* stories =
    found db
      (Printf.sprintf
         "(?1 IS NULL OR n.channel = ?1) AND (?2 IS NULL OR n.kind = ?2) AND (?3 IS NULL OR n.status = ?3 OR %s)" open_)
      ~order:"n.priority DESC, n.created_at DESC, n.rowid"
      [ Db.text_or_null channel; written kind_to_string kind; written state_to_string state ] in
  let wanted kept =
    Option.fold state ~none:true
      ~some:(fun state -> String.equal (state_to_string state) (state_to_string kept.state)) in
  Ok (List.filter wanted (List.map (now ~at ~feeds) stories))

let deadline kept =
  let until = Laws.until_of (Option.map (fun source -> source.credit) kept.source) in
  Option.map Instant.instant (Laws.deadline lasts kept.kind until (Instant.parts kept.created_at))

let edition kept =
  match kept.source with
  | None -> Ok None
  | Some { url; published_at; _ } ->
    Result.map Option.some
      (Signal.digest
         [ `String "reviewed-wire"; `String kept.channel; `String kept.title; `String url; `Float published_at ])

(* -- Changes. -- *)

type cancels = Database.writing -> string -> (unit, string) result

let add db ~channel ~kind ~author ~title ~body ?spoken ~priority ?(state = Laws.Pending) ?by ?piece ~at () =
  let said what = Result.map_error (fun reason -> Printf.sprintf "%s %s" what reason) in
  let* channel = said "channel" (Text.slug channel) in
  let* author = said "author" (Text.handle author) in
  let* title = said "title" (Text.plain ~most:140 title) in
  let* body = said "body" (Text.plain ~most:1200 body) in
  let* spoken = match spoken with
    | None | Some "" -> Ok None
    | Some words -> Result.map Option.some (said "spoken text" (Text.plain ~most:480 words)) in
  let* () = if priority >= 1 && priority <= 5 then Ok () else Error "priority takes 1 to 5" in
  let* id = Database.fresh_id db in
  let* (_ : int) =
    Database.change db
      "INSERT INTO newsroom_items(id, channel, kind, author, title, body, spoken_text, priority, status, handled_by, \
       aired_segment_id, created_at, updated_at) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
      [ Db.text id; Db.text channel; Db.text (kind_to_string kind); Db.text author; Db.text title; Db.text body;
        Db.text_or_null spoken; Db.number priority; Db.text (state_to_string state); Db.text_or_null by;
        Db.text_or_null piece; Db.real at; Db.real at ] in
  let* kept = find (Database.reading db) id in
  Option.to_result kept ~none:"the new story is not there"

let becomes db id state ~at =
  Result.map ignore
    (Database.change db "UPDATE newsroom_items SET status = ?, updated_at = ? WHERE id = ?"
       [ Db.text (state_to_string state); Db.real at; Db.text id ])

let decide db id state ~by ?piece ?spoken ~at () =
  let* kept = find (Database.reading db) id in
  match kept with
  | Some { state = from; _ } when Laws.moves state from ->
    let* () = becomes db id state ~at in
    Result.map (fun _ -> true)
      (Database.change db
         "UPDATE newsroom_items SET handled_by = ?, aired_segment_id = COALESCE(?, aired_segment_id), \
          spoken_text = COALESCE(?, spoken_text) WHERE id = ?"
         [ Db.text by; Db.text_or_null piece; Db.text_or_null spoken; Db.text id ])
  | Some _ | None -> Ok false

let read_out db id ~words ~at =
  let* (_ : int) =
    Database.change db "UPDATE news_sources SET verified_at = ? WHERE item_id = ?" [ Db.real at; Db.text id ] in
  Result.map ignore
    (Database.change db "UPDATE newsroom_items SET spoken_text = ? WHERE id = ?" [ Db.text words; Db.text id ])

let of_the_piece db piece allowed state ~at =
  let* stories = found (Database.reading db) "n.aired_segment_id = ?" [ Db.text piece ] in
  Masc_result_list.iter (fun kept -> if allowed kept.state then becomes db kept.id state ~at else Ok ()) stories

let airs db ~piece ~at = of_the_piece db piece Laws.airs Laws.Aired ~at

let expire db ~(cancel : cancels) ~piece ~at =
  let* () = of_the_piece db piece Laws.stops Laws.Expired ~at in
  cancel db piece

(* -- Recommendations. -- *)

type pick = {
  story : string;
  edition : string;
  pick : Laws.pick;
  checked_at : float;
  from : float;
  until : float;
}

let picks db where values =
  Database.rows db
    (Printf.sprintf
       "SELECT e.item_id, e.edition, e.editor, e.checked_at, e.recommend_from, e.recommend_until, n.status \
        FROM news_editor_picks e JOIN newsroom_items n ON n.id = e.item_id WHERE %s \
        ORDER BY e.checked_at DESC, e.rowid DESC" where) values
    (fun row ->
       let* story = Db.text_at row 0 in
       let* edition = Db.text_at row 1 in
       let* pk_editor = Db.text_or_null_at row 2 in
       let* checked_at = Db.real_at row 3 in
       let* from = Db.real_at row 4 in
       let* until = Db.real_at row 5 in
       let* state = Result.bind (Db.text_at row 6) (named state_to_string states) in
       let pick =
         { Laws.pk_editor; pk_checked = Instant.parts checked_at; pk_from = Instant.parts from;
           pk_until = Instant.parts until } in
       Ok (state, { story; edition; pick; checked_at; from; until }))

let recommend db kept ~editor ~at ~from ~until =
  let* edition = edition kept in
  let* edition = Option.to_result edition ~none:"a recommended story needs a source" in
  Result.map ignore
    (Database.change db
       "INSERT OR REPLACE INTO news_editor_picks(item_id, edition, editor, checked_at, recommend_from, \
        recommend_until) VALUES(?, ?, ?, ?, ?, ?)"
       [ Db.text kept.id; Db.text edition; Db.text_or_null editor; Db.real at; Db.real from; Db.real until ])

let recommended db ~channel ~editor ~at =
  let* picks = picks db "n.channel = ? AND n.status = 'approved'" [ Db.text channel ] in
  Ok (List.filter_map
        (fun (state, pick) -> if Laws.recommended (Instant.parts at) editor state pick.pick then Some pick else None)
        picks)

let pick_of db id =
  Result.map (fun picks -> Option.map snd (List.nth_opt picks 0)) (picks db "e.item_id = ?" [ Db.text id ])

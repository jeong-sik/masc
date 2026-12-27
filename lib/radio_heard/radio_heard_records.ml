module Db = Addon_database
module Json = Addon_records.Json
module Laws = Radio_heard_laws

open Result.Syntax

type t = { db : Db.db; lock : Unix.file_descr }
type key = { programme : string; episode : string }

type about = {
  source : Laws.source;
  publisher : string;
  title : string;
  episode_title : string option;
  aired_at : int option;
  page : string;
}

type answer =
  | Words of { words : string; until : int }
  | No_words of string
  | Not_sent of string

type verdict = Writes of { piece : string; passage : string } | Passes of { why : string }

type refusal =
  | Decided_before
  | No_words_to_decide_on
  | Not_in_the_transcript
  | Trouble of string

type standing =
  | Under_way
  | Unsent of string
  | Missed
  | Without_words of string
  | Unanswered of string
  | Undecided of { until : int }
  | Lapsed
  | Passed_over of { by : string; at : int; why : string }
  | Written of { by : string; at : int; piece : string }

type entry = { key : key; about : about; noted_at : int; standing : standing }

(* -- The file. -- *)

let edition = 1

(* A row that no step below writes is refused by the file itself. *)
let schema = {sql|
CREATE TABLE episodes(
  programme TEXT NOT NULL,
  episode TEXT NOT NULL,
  source TEXT NOT NULL CHECK(source IN ('podcast', 'live')),
  publisher TEXT NOT NULL,
  title TEXT NOT NULL,
  episode_title TEXT,
  aired_at INTEGER,
  page TEXT NOT NULL,
  noted_at INTEGER NOT NULL,
  sent_at INTEGER,
  result TEXT CHECK(result IN ('nothing_sent', 'heard', 'no_transcript', 'unanswered', 'missed')),
  reason TEXT,
  until INTEGER,
  words TEXT,
  passage TEXT,
  decision TEXT CHECK(decision IN ('wrote', 'passed_over')),
  piece TEXT,
  why TEXT,
  decided_by TEXT,
  decided_at INTEGER,
  PRIMARY KEY(programme, episode),
  CHECK(result IS NULL OR (sent_at IS NULL) = (result IN ('nothing_sent', 'missed'))),
  CHECK((result IS 'heard') = (until IS NOT NULL)),
  CHECK(coalesce(result IN ('nothing_sent', 'no_transcript', 'unanswered'), 0) = (reason IS NOT NULL)),
  CHECK(result IS 'heard' OR (words IS NULL AND decision IS NULL)),
  CHECK((passage IS NOT NULL) = (words IS NOT NULL AND decision IS 'wrote')),
  CHECK((decision IS 'wrote') = (piece IS NOT NULL)),
  CHECK((decision IS 'passed_over') = (why IS NOT NULL)),
  CHECK((decision IS NULL) = (decided_by IS NULL)),
  CHECK((decision IS NULL) = (decided_at IS NULL))
) STRICT;
|sql}

let single db sql = Result.bind (Db.rows db sql [] (fun row -> Db.number_at row 0)) Db.only

let set db name value =
  let* () = Db.run db (Printf.sprintf "PRAGMA %s = %d" name value) in
  let* found = single db ("PRAGMA " ^ name) in
  if found = value then Ok () else Error (Printf.sprintf "SQLite does not take %s = %d" name value)

let on = 1
let extra = 3

let prepare db =
  let* () = Sqlite_file.configure_lock_wait db in
  (* The write-ahead log would keep the words after they are removed. *)
  let* () = Result.map_error Sqlite_file.journal_error_to_string (Sqlite_file.set_journal db Sqlite_file.Delete) in
  let* () = set db "secure_delete" on in
  (* A commit removes the journal. When the power fails before the folder is on
     the disk too, the journal is back and undoes the commit, and a recording
     that was handed over would be sent again. *)
  let* () = set db "synchronous" extra in
  Db.within db "BEGIN IMMEDIATE" (fun db ->
    let* found = single db "PRAGMA user_version" in
    let* tables = single db "SELECT count(*) FROM sqlite_schema" in
    if found = edition then Ok ()
    else if found = 0 && tables = 0 then
      let* () = Db.run db schema in
      Db.run db (Printf.sprintf "PRAGMA user_version = %d" edition)
    else Error "heard.sqlite3 is of another edition of the station")

let file_only_for_us = 0o600

(* Neither file is handed on to a program that the station starts. *)
let own_file path = Unix.openfile path [ Unix.O_RDWR; Unix.O_CREAT; Unix.O_CLOEXEC ] file_only_for_us

let transaction t act = Db.caught (fun () -> Db.within t.db "BEGIN IMMEDIATE" act)

let close t =
  ignore (Sqlite3.db_close t.db : bool);
  Unix.close t.lock

(* -- One row. -- *)

type record = {
  key : key;
  about : about;
  noted_at : int;
  state : Laws.episode;
  reason : string option;
  kept : (string, string) Laws.kept option;  (* of an episode that was heard *)
  why : string option;
  decided : (string * int) option;
}

let columns =
  "programme, episode, source, publisher, title, episode_title, aired_at, page, noted_at, sent_at, result, reason, \
   until, words, passage, decision, piece, why, decided_by, decided_at"

let expected what = Option.to_result ~none:("heard.sqlite3 has an episode with a strange " ^ what)
let strange what = expected what None
let source_to_text = function Laws.Podcast -> "podcast" | Laws.Live -> "live"

let source_of_text = function
  | "podcast" -> Ok Laws.Podcast
  | "live" -> Ok Laws.Live
  | _ -> strange "source"

(* An episode without a result is one that a program is busy with. *)
let result_to_text = function
  | Laws.Fetching | Laws.Handed_over -> None
  | Laws.Nothing_sent -> Some "nothing_sent"
  | Laws.Over Laws.Heard -> Some "heard"
  | Laws.Over Laws.No_transcript -> Some "no_transcript"
  | Laws.Over Laws.Unanswered -> Some "unanswered"
  | Laws.Over Laws.Missed -> Some "missed"

let state_of_columns ~result ~sent_at = match result, sent_at with
  | None, None -> Ok Laws.Fetching
  | None, Some (_ : int) -> Ok Laws.Handed_over
  | Some "nothing_sent", _ -> Ok Laws.Nothing_sent
  | Some "heard", _ -> Ok (Laws.Over Laws.Heard)
  | Some "no_transcript", _ -> Ok (Laws.Over Laws.No_transcript)
  | Some "unanswered", _ -> Ok (Laws.Over Laws.Unanswered)
  | Some "missed", _ -> Ok (Laws.Over Laws.Missed)
  | Some _, _ -> strange "result"

let decision_of_columns ~decision ~piece = match decision, piece with
  | None, None -> Ok None
  | Some "wrote", Some piece -> Ok (Some (Laws.Wrote piece))
  | Some "passed_over", None -> Ok (Some Laws.Passed_over)
  | (None | Some _), (None | Some _) -> strange "decision"

let read row =
  let* programme = Db.text_at row 0 in
  let* episode = Db.text_at row 1 in
  let* source = Result.bind (Db.text_at row 2) source_of_text in
  let* publisher = Db.text_at row 3 in
  let* title = Db.text_at row 4 in
  let* episode_title = Db.text_or_null_at row 5 in
  let* aired_at = Db.number_or_null_at row 6 in
  let* page = Db.text_at row 7 in
  let* noted_at = Db.number_at row 8 in
  let* sent_at = Db.number_or_null_at row 9 in
  let* result = Db.text_or_null_at row 10 in
  let* reason = Db.text_or_null_at row 11 in
  let* until = Db.number_or_null_at row 12 in
  let* k_text = Db.text_or_null_at row 13 in
  let* k_passage = Db.text_or_null_at row 14 in
  let* decision = Db.text_or_null_at row 15 in
  let* piece = Db.text_or_null_at row 16 in
  let* why = Db.text_or_null_at row 17 in
  let* decided_by = Db.text_or_null_at row 18 in
  let* decided_at = Db.number_or_null_at row 19 in
  let* state = state_of_columns ~result ~sent_at in
  let* k_decision = decision_of_columns ~decision ~piece in
  let kept = Option.map (fun k_until -> { Laws.k_until; k_text; k_passage; k_decision }) until in
  let decided = match decided_by, decided_at with
    | Some by, Some at -> Some (by, at)
    | (None | Some _), (None | Some _) -> None in
  Ok { key = { programme; episode }; about = { source; publisher; title; episode_title; aired_at; page };
       noted_at; state; reason; kept; why; decided }

let of_key key = [ Db.text key.programme; Db.text key.episode ]

let find db key =
  let* found =
    Db.rows db ("SELECT " ^ columns ^ " FROM episodes WHERE programme = ? AND episode = ?") (of_key key) read in
  Ok (List.nth_opt found 0)

let state_in db key = Result.map (Option.map (fun record -> record.state)) (find db key)
let known t key = Db.caught (fun () -> state_in t.db key)

let changes_one db sql values =
  let* changed = Db.change db sql values in
  if changed = 1 then Ok () else Error "the episode is not in heard.sqlite3 as it was expected"

(* -- The steps. -- *)

let note db ~now key about ~result =
  changes_one db
    "INSERT INTO episodes(programme, episode, source, publisher, title, episode_title, aired_at, page, \
     noted_at, result) \
     VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?) \
     ON CONFLICT(programme, episode) DO UPDATE SET source = excluded.source, publisher = excluded.publisher, \
     title = excluded.title, episode_title = excluded.episode_title, aired_at = excluded.aired_at, \
     page = excluded.page, noted_at = excluded.noted_at, result = excluded.result, reason = NULL"
    (of_key key
     @ [ Db.text (source_to_text about.source); Db.text about.publisher; Db.text about.title;
         Db.text_or_null about.episode_title; Db.number_or_null about.aired_at; Db.text about.page; Db.number now;
         Db.text_or_null (result_to_text result) ])

let start t ~now key about =
  transaction t (fun db ->
    let* known = state_in db key in
    if Laws.may_start about.source known then note db ~now key about ~result:Laws.Fetching
    else Error "this episode is not fetched again")

let miss t ~now key about =
  transaction t (fun db ->
    let* known = state_in db key in
    match known with
    | None -> note db ~now key about ~result:(Laws.Over Laws.Missed)
    | Some _ -> Error "this episode is known already")

let hand_over t ~now key =
  transaction t (fun db ->
    changes_one db
      "UPDATE episodes SET sent_at = ? WHERE programme = ? AND episode = ? AND result IS NULL AND sent_at IS NULL"
      (Db.number now :: of_key key))

(* What was not sent has no [sent_at], so that it can be sent. *)
let finish db key state ~reason ~heard =
  let until, words = match (heard : (string, string) Laws.kept option) with
    | Some kept -> Some kept.k_until, kept.k_text
    | None -> None, None in
  let left_us = match state with
    | Laws.Fetching | Laws.Nothing_sent -> false
    | Laws.Handed_over | Laws.Over _ -> true in
  changes_one db
    "UPDATE episodes SET result = ?, reason = ?, until = ?, words = ?, sent_at = iif(?, sent_at, NULL) \
     WHERE programme = ? AND episode = ? AND result IS NULL"
    ([ Db.text_or_null (result_to_text state); Db.text_or_null reason; Db.number_or_null until;
       Db.text_or_null words; Db.number (Bool.to_int left_us) ]
     @ of_key key)

let answer t ~now ~chosen key said =
  transaction t (fun db ->
    let* state = state_in db key in
    match state, said with
    | Some Laws.Handed_over, Words { words; until } ->
      let kept = { Laws.k_until = until; k_text = Some words; k_passage = None; k_decision = None } in
      finish db key (Laws.answered Laws.Transcript) ~reason:None
        ~heard:(Some (Laws.tidied now (chosen key.programme) kept))
    | Some Laws.Handed_over, No_words reason ->
      finish db key (Laws.answered Laws.Refusal) ~reason:(Some reason) ~heard:None
    | Some (Laws.Fetching | Laws.Handed_over), Not_sent reason ->
      finish db key (Laws.answered Laws.Nothing_left) ~reason:(Some reason) ~heard:None
    | Some Laws.Fetching, (Words _ | No_words _)
    | (None | Some (Laws.Nothing_sent | Laws.Over _)), (Words _ | No_words _ | Not_sent _) ->
      Error "nobody waits for this answer")

let settle t =
  transaction t (fun db ->
    let* left = Db.rows db ("SELECT " ^ columns ^ " FROM episodes WHERE result IS NULL") [] read in
    Masc_result_list.iter
      (fun record ->
        finish db record.key (Laws.settled record.state) ~reason:(Some "the station stopped before it was done")
          ~heard:None)
      left)

(* -- The words. -- *)

let tidy t ~now ~chosen =
  transaction t (fun db ->
    let* records =
      Db.rows db ("SELECT " ^ columns ^ " FROM episodes WHERE words IS NOT NULL OR passage IS NOT NULL") [] read in
    Masc_result_list.iter
      (fun record -> match Option.map (Laws.tidied now (chosen record.key.programme)) record.kept with
        | Some { Laws.k_text = None; k_passage = None; _ } ->
          changes_one db "UPDATE episodes SET words = NULL, passage = NULL WHERE programme = ? AND episode = ?"
            (of_key record.key)
        | Some { Laws.k_text = Some _; _ } | Some { Laws.k_passage = Some _; _ } | None -> Ok ())
      records)

(* [chosen] is not ours and may raise anything. What [act] says or raises is
   what went wrong, also when the file cannot be closed after it. *)
let or_close close act =
  let close () = try close () with Unix.Unix_error _ | Sqlite3.Error _ -> () in
  match act () with
  | Ok _ as opened -> opened
  | Error _ as refused -> close (); refused
  | exception exn ->
    let trace = Printexc.get_raw_backtrace () in
    close ();
    Printexc.raise_with_backtrace exn trace

let open_ ~state ~now ~chosen =
  Db.caught (fun () ->
    let lock = own_file (Filename.concat state "heard.lock") in
    or_close (fun () -> Unix.close lock) (fun () ->
      if not (Storage_file_lock.try_lock lock Storage_file_lock.Exclusive) then
        Error "another program listens for this station"
      else
        let path = Filename.concat state "heard.sqlite3" in
        Unix.close (own_file path);
        let t = { db = Sqlite3.db_open path; lock } in
        or_close (fun () -> ignore (Sqlite3.db_close t.db : bool)) (fun () ->
          let* () = prepare t.db in
          let* () = settle t in
          let* () = tidy t ~now ~chosen in
          Ok t)))

let kept_in db key =
  let* record = find db key in
  Ok (Option.bind record (fun record -> record.kept))

let words t ~now ~chosen key =
  Db.caught (fun () ->
    let* kept = kept_in t.db key in
    Ok (Option.bind kept (fun kept -> (Laws.tidied now (chosen key.programme) kept).Laws.k_text)))

let store_decision db ~now key ~by ~why (kept : (string, string) Laws.kept) =
  let decision, piece = match kept.k_decision with
    | Some (Laws.Wrote piece) -> Some "wrote", Some piece
    | Some Laws.Passed_over -> Some "passed_over", None
    | None -> None, None in
  changes_one db
    "UPDATE episodes SET passage = ?, decision = ?, piece = ?, why = ?, decided_by = ?, decided_at = ? \
     WHERE programme = ? AND episode = ?"
    ([ Db.text_or_null kept.k_passage; Db.text_or_null decision; Db.text_or_null piece; Db.text_or_null why;
       Db.text by; Db.number now ]
     @ of_key key)

let decide t ~now ~chosen key ~by verdict =
  let refuse why = Ok (Error why) in
  let decided =
    transaction t (fun db ->
      let* kept = kept_in db key in
      match kept with
      | None -> refuse No_words_to_decide_on
      | Some kept ->
        let law, why = match verdict with
          | Writes { piece; passage } -> Laws.Writes (piece, passage), None
          | Passes { why } -> Laws.Passes, Some why in
        (match Laws.decided now (chosen key.programme) law kept, kept.k_decision with
         | None, Some _ -> refuse Decided_before
         | None, None -> refuse No_words_to_decide_on
         | Some made, _ ->
           let transcript = Option.value kept.k_text ~default:"" in
           let said passage = (not (Json.is_blank passage)) && Json.contains transcript ~sub:passage in
           if Option.fold ~none:true ~some:said made.k_passage then
             Result.map Result.ok (store_decision db ~now key ~by ~why made)
           else refuse Not_in_the_transcript)) in
  match decided with
  | Ok decided -> decided
  | Error why -> Error (Trouble why)

(* -- What became of them. -- *)

let standing ~now ~chosen record =
  let reason = expected "reason" record.reason in
  match record.state with
  | Laws.Fetching | Laws.Handed_over -> Ok Under_way
  | Laws.Nothing_sent -> Result.map (fun reason -> Unsent reason) reason
  | Laws.Over Laws.Missed -> Ok Missed
  | Laws.Over Laws.No_transcript -> Result.map (fun reason -> Without_words reason) reason
  | Laws.Over Laws.Unanswered -> Result.map (fun reason -> Unanswered reason) reason
  | Laws.Over Laws.Heard ->
    let* kept = expected "time to keep its words" record.kept in
    (match kept.k_decision with
     | None ->
       let readable = Laws.tidied now (chosen record.key.programme) kept in
       Ok (if Option.is_some readable.k_text then Undecided { until = kept.k_until } else Lapsed)
     | Some decision ->
       let* by, at = expected "editor" record.decided in
       (match decision with
        | Laws.Wrote piece -> Ok (Written { by; at; piece })
        | Laws.Passed_over ->
          let* why = expected "decision" record.why in
          Ok (Passed_over { by; at; why })))

let entries t ~now ~chosen ~since =
  Db.caught (fun () ->
    Db.rows t.db
      ("SELECT " ^ columns ^ " FROM episodes WHERE noted_at >= ? ORDER BY noted_at DESC, programme, episode")
      [ Db.number since ]
      (fun row ->
        let* record = read row in
        let* standing = standing ~now ~chosen record in
        Ok { key = record.key; about = record.about; noted_at = record.noted_at; standing }))

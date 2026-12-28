module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Laws = Radio_panel_laws
module Piece = Radio_store_piece

open Result.Syntax

type kept = {
  ask : Laws.ask;
  review : string option;
  shared : bool;
  reason : string option;
  created_at : float;
  updated_at : float;
  question : Piece.kept option;
  reply : Piece.kept option;
}

let piece (kept : Piece.kept) = kept.piece

let exchange kept =
  { Laws.ex_ask = kept.ask; ex_question = Option.map piece kept.question; ex_reply = Option.map piece kept.reply }

let state_to_string = function
  | Laws.Open -> "open"
  | Laws.Answered -> "answered"
  | Laws.Declined -> "declined"
  | Laws.Withdrawn -> "withdrawn"
  | Laws.Expired -> "expired"

let state_of_string text =
  List.find_opt (fun state -> String.equal (state_to_string state) text)
    Laws.[ Open; Answered; Declined; Withdrawn; Expired ]

(* -- Rows. -- *)

let names =
  [ "id"; "channel"; "thread_id"; "host"; "guest"; "prompt"; "turn_index"; "ask_segment_id"; "reply_segment_id";
    "callout_guest"; "state"; "created_at"; "updated_at"; "share_for_review"; "reply_review_id"; "decline_reason" ]

let question_at = List.length names
let reply_at = question_at + Piece.width
let after_the_columns = reply_at + Piece.width

let state_at row column =
  let* text = Db.text_at row column in
  Option.to_result (state_of_string text) ~none:(Printf.sprintf "%S is no state of a question" text)

let read row =
  let* ak_id = Db.text_at row 0 in
  let* ak_channel = Db.text_at row 1 in
  let* ak_thread = Db.text_at row 2 in
  let* ak_host = Db.text_at row 3 in
  let* ak_guest = Db.text_at row 4 in
  let* ak_prompt = Db.text_at row 5 in
  let* ak_turn = Db.number_at row 6 in
  let* ak_question = Db.text_or_null_at row 7 in
  let* ak_reply = Db.text_or_null_at row 8 in
  let* ak_callout = Db.text_or_null_at row 9 in
  let* ak_state = state_at row 10 in
  let* created_at = Db.real_at row 11 in
  let* updated_at = Db.real_at row 12 in
  let* shared = Column.flag_at row 13 in
  let* review = Db.text_or_null_at row 14 in
  let* reason = Db.text_or_null_at row 15 in
  let* question = Piece.read row question_at in
  let* reply = Piece.read row reply_at in
  Ok { ask =
         { ak_id; ak_channel; ak_thread; ak_host; ak_guest; ak_prompt; ak_turn; ak_question; ak_reply; ak_callout;
           ak_state; ak_created = Instant.parts created_at; ak_updated = Instant.parts updated_at };
       review; shared; reason; created_at; updated_at; question; reply }

let rows db ?(from = "panel_asks a") ?(extra = []) where values more =
  let own = List.map (fun name -> "a." ^ name) names in
  let wanted = String.concat ", " (own @ (Piece.columns "q" :: Piece.columns "r" :: extra)) in
  Database.rows db
    (Printf.sprintf
       "SELECT %s FROM %s LEFT JOIN segments q ON q.id = a.ask_segment_id \
        LEFT JOIN segments r ON r.id = a.reply_segment_id WHERE %s" wanted from where)
    values
    (fun row ->
       let* kept = read row in
       more kept row)

let found db ?from where values = rows db ?from where values (fun kept _ -> Ok kept)
let one db where value = Result.map (fun asks -> List.nth_opt asks 0) (found db where [ Db.text value ])
let find db id = one db "a.id = ?" id
let by_question db piece = one db "a.ask_segment_id = ?" piece
let by_reply db piece = one db "a.reply_segment_id = ?" piece

type order = By_question | By_reply | Latest_question

(* Find earlier questions through the reply and decision indexes.
   The joined rows supply the same two real pieces to both reports.
   The slot of a specified programme can carry an earlier turn. *)
let in_slot db ~channel ~first ~past ~programme ~range ~after ~restart ~previous:(at, id) ~order =
  let from =
    "panel_asks a JOIN ( \
       SELECT id FROM segments WHERE channel=?1 AND kind='voice' AND started_at>=?2 AND started_at<?3 \
       UNION SELECT previous.ask_segment_id FROM segments r \
         JOIN panel_asks previous ON previous.reply_segment_id=r.id \
         WHERE ?8=0 AND r.channel=?1 AND r.started_at>=?2 AND r.started_at<?3 AND r.programme_key=?4 \
       UNION SELECT ask_segment_id FROM panel_asks WHERE ?8=0 AND channel=?1 \
         AND state IN ('declined','expired') AND updated_at<?3 \
         AND (updated_at>=?2 OR ?9 IS NULL OR updated_at>?9 OR (updated_at=?9 AND ask_segment_id=?10)) \
     ) candidates ON candidates.id=a.ask_segment_id" in
  let order_by = match order with
    | By_question -> "q.started_at,a.id"
    | Latest_question -> "q.start_seq DESC,q.started_at DESC,q.rowid DESC"
    | By_reply -> "r.start_seq DESC,r.started_at DESC,a.turn_index DESC,a.id" in
  found db ~from
    ("a.channel=?1 AND q.channel=?1 AND q.started_at<?3 \
       AND (?4 IS NULL OR (q.programme_key=?4 AND NOT EXISTS ( \
         SELECT 1 FROM channel_closures c WHERE c.channel=q.channel \
           AND c.closed_at=q.started_at AND c.segment_id=q.id))) \
       AND (?7 IS NULL OR q.started_at>?7) AND (?8=0 OR q.started_at>=?2) \
       AND (?6 IS NULL OR q.start_seq<=?6) AND (?5 IS NULL OR q.started_at<?2 OR q.start_seq>?5) \
     ORDER BY " ^ order_by)
    [ Db.text channel; Db.number first; Db.number past; Db.text_or_null programme;
      Db.number_or_null (Option.map fst range); Db.number_or_null (Option.map snd range);
      Column.real_or_null after; Column.flag (restart || Option.is_none programme);
      Column.real_or_null at; Db.text_or_null id ]

let conversation db ~channel ~thread =
  found db "a.thread_id = ? AND a.channel = ? ORDER BY a.turn_index DESC" [ Db.text thread; Db.text channel ]

(* -- Changes. -- *)

let state value = Db.text (state_to_string value)

let add db kept =
  let ask = kept.ask in
  Result.map ignore
    (Database.change db
       "INSERT INTO panel_asks(id, channel, thread_id, host, guest, prompt, turn_index, ask_segment_id, state, \
        created_at, updated_at, reply_review_id) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
       [ Db.text ask.ak_id; Db.text ask.ak_channel; Db.text ask.ak_thread; Db.text ask.ak_host; Db.text ask.ak_guest;
         Db.text ask.ak_prompt; Db.number ask.ak_turn; Db.text_or_null ask.ak_question; state ask.ak_state;
         Db.real kept.created_at; Db.real kept.updated_at; Db.text_or_null kept.review ])

let save db kept =
  let ask = kept.ask in
  let* changed = Database.change db
      "UPDATE panel_asks SET state = ?, reply_segment_id = ?, callout_guest = ?, share_for_review = ?, \
       decline_reason = ?, updated_at = ? WHERE id = ?"
      [ state ask.ak_state; Db.text_or_null ask.ak_reply; Db.text_or_null ask.ak_callout; Column.flag kept.shared;
        Db.text_or_null kept.reason; Db.real kept.updated_at; Db.text ask.ak_id ] in
  if changed <> 1 then Error "The invitation decision was not saved"
  else match kept.review with
    | Some id when not (Laws.undecided ask.ak_state) ->
      Database.invitations db (Radio_store_unread.remove id)
    | None | Some _ -> Ok ()

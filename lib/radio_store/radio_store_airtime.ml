module Aired = Radio_store_aired
module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Laws = Radio_aircheck_laws
module Shifts = Radio_store_shifts

open Result.Syntax

type observation = {
  seq : int;
  programme : string;
  observed : float;
  after : int option;
  through : int option;
}

let observation db (kept : Shifts.kept) =
  let shift = kept.shift in
  let+ rows = Database.rows db
      "SELECT seq,programme_key,observed_at,after_start_seq,through_start_seq \
       FROM shift_airtime WHERE shift_id=? AND channel=? ORDER BY seq DESC LIMIT 1"
      [ Db.text shift.sh_id; Db.text shift.sh_channel ]
      (fun row ->
        let* seq = Db.number_at row 0 in
        let* programme = Db.text_at row 1 in
        let* observed = Db.real_at row 2 in
        let* after = Db.number_or_null_at row 3 in
        let+ through = Db.number_or_null_at row 4 in
        { seq; programme; observed; after; through }) in
  List.nth_opt rows 0

(* Before start numbers were logged, even a brief closure or a second
   observation makes attribution to a single booking uncertain. *)
let ambiguous db (kept : Shifts.kept) =
  let s = kept.shift in
  let+ rows = Database.rows db
      "SELECT 1 FROM shift_history WHERE channel=?1 AND slot_start=?2 \
         AND (id<>?4 OR status IN ('released','superseded')) \
       UNION ALL SELECT 1 FROM channel_closures WHERE channel=?1 AND closed_at>=?2 AND closed_at<?3 \
       UNION ALL SELECT 1 FROM shift_airtime WHERE channel=?1 AND observed_at>=?2 AND observed_at<?3 \
         GROUP BY channel HAVING COUNT(*)>1 LIMIT 1"
      [ Db.text s.sh_channel; Db.number s.sh_start; Db.number s.sh_end; Db.text s.sh_id ]
      (fun row -> Column.flag_at row 0) in
  not (List.is_empty rows)

let archive db (kept : Shifts.kept) mark =
  let s = kept.shift in
  let first = float_of_int s.sh_start and past = float_of_int s.sh_end in
  let span first floor ceiling : Aired.span =
    { channel = s.sh_channel; host = s.sh_host; programme = mark.programme;
      first; past; through = past; floor; ceiling; archived = true } in
  let* uncertain = if Option.is_none mark.after then ambiguous db kept else Ok false in
  let bounds = Laws.interval (Option.is_some mark.after) (Option.is_some mark.through) uncertain in
  match bounds, mark.after, mark.through with
  | Uncertain, _, _ -> Ok None
  | Legacy, None, None ->
    let since = Float.max first (Float.max kept.created_at mark.observed) in
    Ok (Some (span since 0 None))
  | Recorded, Some floor, Some ceiling when floor >= 0 && ceiling >= floor ->
    Ok (Some (span first floor (Some ceiling)))
  | (Legacy | Recorded), _, _ -> Error "inconsistent microphone start numbers"

let previous db (kept : Shifts.kept) =
  let s = kept.shift in
  let+ rows = Database.rows db
      "SELECT id FROM shifts s WHERE host=?1 AND channel=?2 AND status='completed' \
       AND slot_start<?3 AND slot_end<=?3 AND EXISTS ( \
         SELECT 1 FROM shift_airtime a WHERE a.shift_id=s.id AND a.channel=s.channel) \
       ORDER BY slot_start DESC LIMIT 1"
      [ Db.text s.sh_host; Db.text s.sh_channel; Db.number s.sh_start ] (fun row -> Db.text_at row 0) in
  List.nth_opt rows 0

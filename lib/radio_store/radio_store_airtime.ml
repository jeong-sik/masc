module Aired = Radio_store_aired
module Database = Radio_store_database
module Db = Addon_database
module Laws = Radio_aircheck_laws
module Shifts = Radio_store_shifts

open Result.Syntax

type observation = {
  seq : int;
  programme : string;
  after : int option;
  through : int option;
}

let sequence row column =
  let* value = Db.number_or_null_at row column in
  match value with
  | Some n when n < 0 -> Error "negative microphone start number"
  | None | Some _ -> Ok value

let observation db (kept : Shifts.kept) =
  let shift = kept.shift in
  let+ rows = Database.rows db
      "SELECT seq,programme_key,after_start_seq,through_start_seq \
       FROM shift_airtime WHERE shift_id=? AND channel=? ORDER BY seq DESC LIMIT 1"
      [ Db.text shift.sh_id; Db.text shift.sh_channel ]
      (fun row ->
        let* seq = Db.number_at row 0 in
        let* programme = Db.text_at row 1 in
        let* after = sequence row 2 in
        let+ through = sequence row 3 in
        { seq; programme; after; through }) in
  List.nth_opt rows 0

let archive (kept : Shifts.kept) mark =
  let s = kept.shift in
  match Laws.interval mark.after mark.through with
  | Incomplete -> Ok None
  | Reversed -> Error "inconsistent microphone start numbers"
  | Recorded (floor, last) ->
    let past = float_of_int s.sh_end in
    Ok (Some { Aired.channel = s.sh_channel; host = s.sh_host; programme = mark.programme;
               first = float_of_int s.sh_start; past; through = past;
               floor; ceiling = Some last; archived = true })

let previous db (kept : Shifts.kept) =
  let s = kept.shift in
  let+ rows = Database.rows db
      "SELECT id FROM shifts s WHERE host=?1 AND channel=?2 AND status='completed' \
       AND slot_start<?3 AND slot_end<=?3 AND EXISTS ( \
         SELECT 1 FROM shift_airtime a WHERE a.shift_id=s.id AND a.channel=s.channel) \
       ORDER BY slot_start DESC LIMIT 1"
      [ Db.text s.sh_host; Db.text s.sh_channel; Db.number s.sh_start ] (fun row -> Db.text_at row 0) in
  List.nth_opt rows 0

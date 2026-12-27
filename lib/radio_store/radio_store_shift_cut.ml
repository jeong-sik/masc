module Airtime = Radio_store_airtime
module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Laws = Radio_aircheck_laws
module Presenters = Radio_store_presenters
module Shifts = Radio_store_shifts

open Result.Syntax

type edge = Entire | After of float | From_start
type t = {
  slot : Radio_shifts_laws.shift;
  key : string;
  observed : bool;
  range : (int * int) option;
  edge : edge;
  changes : float array;
}

(* [seq] orders microphone observations, including a silent handover.
   Only [after_start_seq] is a position in the same ledger as a segment's
   [start_seq]. A later controller can set the clock back into this hour.
   Keep that entire observation out of both sides of the cut. *)
let observations =
  "WITH observed AS ( \
     SELECT seq,shift_id,observed_at,programme_key,after_start_seq FROM shift_airtime \
     WHERE channel=?1 AND (?6 IS NULL OR after_start_seq BETWEEN 0 AND ?6)) "

(* A superseded booking only interrupted the programme if it actually
   held the microphone. A closure is tied to the piece that was playing. *)
let interruption db params =
  let* rows = Database.rows db
      (observations ^
       ", stopped AS ( \
         SELECT id,updated_at FROM shifts WHERE channel=?1 AND status IN ('superseded','released') \
         UNION ALL SELECT id,updated_at FROM shift_history WHERE channel=?1 AND status IN ('superseded','released') \
       ), interruptions AS ( \
         SELECT MAX(updated_at) AS at FROM stopped s WHERE updated_at<?3 AND EXISTS ( \
           SELECT 1 FROM observed a WHERE a.shift_id=s.id AND a.observed_at<=s.updated_at) \
         UNION ALL SELECT MAX(c.closed_at) FROM channel_closures c JOIN segments piece ON piece.id=c.segment_id \
           WHERE c.channel=?1 AND c.closed_at<?3 AND (?6 IS NULL OR piece.start_seq<=?6) \
       ) SELECT MAX(at) FROM ( \
         SELECT MAX(started_at) AS at FROM segments WHERE channel=?1 AND started_at<?2 \
           AND programme_key IS NOT ?4 AND (?6 IS NULL OR start_seq<=?6) \
         UNION ALL SELECT MAX(observed_at) FROM observed WHERE observed_at<?2 AND programme_key<>?4 \
         UNION ALL SELECT MAX(started_at) FROM segments WHERE channel=?1 \
           AND started_at<(SELECT MAX(at) FROM interruptions) AND (?6 IS NULL OR start_seq<=?6))")
      params (fun row -> Column.real_or_null_at row 0) in
  Db.only rows

let live_interruption db ~channel ~programme ~now =
  (* [interruption] has an exclusive end. Include an observation at
     the exact time of this live read, including a silent handover. *)
  let past = Db.real (Float.next_after now Float.infinity) in
  interruption db [ Db.text channel; past; past; Db.text programme;
                    Db.number_or_null None; Db.number_or_null None ]

let previous_assignment db params =
  let+ rows = Database.rows db
      (observations ^ "SELECT 1 FROM observed WHERE observed_at>=?2 AND observed_at<?3 AND seq<?7 LIMIT 1")
      params (fun row -> Column.flag_at row 0) in
  not (List.is_empty rows)

let variables (s : Radio_shifts_laws.shift) key after through =
  [ Db.text s.sh_channel; Db.number s.sh_start; Db.number s.sh_end; Db.text key;
    Db.number_or_null after; Db.number_or_null through ]

let read db (kept : Shifts.kept) =
  let slot = kept.shift in
  let first = float_of_int slot.sh_start in
  let* observation = Airtime.observation db kept in
  let* key, range, seq = match observation with
    | None ->
      let+ key = Presenters.booking_key kept in
      key, None, None
    | Some mark ->
      match Laws.interval mark.after mark.through with
      | Recorded (first, last) -> Ok (mark.programme, Some (first, last), Some mark.seq)
      | Incomplete -> Ok (mark.programme, None, None)
      | Reversed -> Error "the assignment ends before it starts" in
  let after = Option.map fst range and through = Option.map snd range in
  let bounds = variables slot key after through in
  let params = bounds @ [ Db.number_or_null seq ] in
  let* last = interruption db bounds in
  let* earlier = match seq with
    | Some _ -> previous_assignment db params
    | None -> Ok false in
  let other = Option.fold ~none:false ~some:(fun at -> at >= first) last in
  let edge =
    if Laws.restart_at_cut (Option.is_some seq) other earlier then From_start
    else Option.fold ~none:Entire ~some:(fun at -> After at) last in
  let+ changes = Database.rows db
      (observations ^
       "SELECT started_at FROM segments WHERE channel=?1 AND started_at>=?2 AND started_at<?3 \
         AND programme_key IS NOT ?4 AND (?5 IS NULL OR (start_seq>?5 AND start_seq<=?6)) \
       UNION ALL SELECT observed_at FROM observed WHERE observed_at>=?2 AND observed_at<?3 \
         AND programme_key<>?4 AND (?5 IS NULL OR (seq>?7 AND after_start_seq>=?5)) ORDER BY 1")
      params (fun row -> Db.real_at row 0) in
  { slot; key; observed = Option.is_some observation; range; edge; changes = Array.of_list changes }

let since t at = match t.edge with
  | Entire -> true
  | After previous -> at > previous
  | From_start -> at >= float_of_int t.slot.sh_start

let parameters t =
  let at = match t.edge with After stamp -> Some stamp | Entire | From_start -> None in
  variables t.slot t.key (Option.map fst t.range) (Option.map snd t.range) @
  [ Column.real_or_null at; Column.flag (t.edge = From_start) ]

let next_change t at =
  let rec first low high =
    if low = high then
      if high < Array.length t.changes then Some (Instant.parts t.changes.(high)) else None
    else
      let mid = low + ((high - low) / 2) in
      if t.changes.(mid) < at then first (mid + 1) high else first low mid in
  first 0 (Array.length t.changes)

let continuous t first last =
  Laws.continuous (since t first) (next_change t first) (Instant.parts last)

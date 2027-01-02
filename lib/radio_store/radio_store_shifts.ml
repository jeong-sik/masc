module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Laws = Radio_shifts_laws
module Text = Radio_station.Text

open Result.Syntax

type kept = {
  shift : Laws.shift;
  booking : string option;
  breaks_delivered : int;
  missed_breaks : int;
  last_checkin_at : float option;
  created_at : float;
  updated_at : float;
}

let statuses = Laws.[ Invited; Committed; On_air; Completed; Declined; Released; Superseded ]

let status_to_string = function
  | Laws.Invited -> "invited"
  | Laws.Committed -> "committed"
  | Laws.On_air -> "on_air"
  | Laws.Completed -> "completed"
  | Laws.Declined -> "declined"
  | Laws.Released -> "released"
  | Laws.Superseded -> "superseded"

let status_of_string text = List.find_opt (fun status -> String.equal (status_to_string status) text) statuses
let status value = Db.text (status_to_string value)

let status_at row column =
  let* text = Db.text_at row column in
  Option.to_result (status_of_string text) ~none:(Printf.sprintf "%S is no status of a shift" text)

(* -- What somebody asks for. -- *)

let longest_title = 120
let longest_note = 200

let a_note = Text.plain ~most:longest_note

let shift ~channel ~start ~until ~title ~host ~status ~roster ~note =
  let* sh_channel = Text.slug channel in
  let* sh_host = Text.handle host in
  let* sh_title = if title = "" then Ok sh_channel else Text.plain ~most:longest_title title in
  let* sh_note = if note = "" then Ok "" else a_note note in
  if start < 0 || until <= start then Error "a shift ends after it starts"
  else
    Ok { Laws.sh_id = ""; sh_channel; sh_start = start; sh_end = until; sh_title; sh_host; sh_status = status;
         sh_note; sh_roster = roster }

(* -- Rows. -- *)

let columns =
  "id, channel, slot_start, slot_end, show_title, host, status, note, roster_managed, programme_booking_id, \
   breaks_delivered, missed_breaks, last_checkin_at, created_at, updated_at"


let read row =
  let* sh_id = Db.text_at row 0 in
  let* sh_channel = Db.text_at row 1 in
  let* sh_start = Db.number_at row 2 in
  let* sh_end = Db.number_at row 3 in
  let* sh_title = Db.text_at row 4 in
  let* sh_host = Db.text_at row 5 in
  let* sh_status = status_at row 6 in
  let* sh_note = Db.text_at row 7 in
  let* sh_roster = Column.flag_at row 8 in
  let* booking = Db.text_or_null_at row 9 in
  let* breaks_delivered = Db.number_at row 10 in
  let* missed_breaks = Db.number_at row 11 in
  let* last_checkin_at = Radio_store_column.real_or_null_at row 12 in
  let* created_at = Db.real_at row 13 in
  let* updated_at = Db.real_at row 14 in
  Ok { shift = { sh_id; sh_channel; sh_start; sh_end; sh_title; sh_host; sh_status; sh_note; sh_roster };
       booking; breaks_delivered; missed_breaks; last_checkin_at; created_at; updated_at }

let found db where values =
  Database.rows db (Printf.sprintf "SELECT %s FROM shifts WHERE %s" columns where) values read

let first_of db where values = Result.map (fun shifts -> List.nth_opt shifts 0) (found db where values)

(* -- Questions. -- *)

let find db id = first_of db "id = ?" [ Db.text id ]

let at_place db ~channel ~start =
  first_of db "channel = ? AND slot_start = ?" [ Db.text channel; Db.number start ]

let most_coming = 100

let retained db ~channel ~since ~through =
  found db "channel = ? AND slot_end > ? AND slot_start <= ?"
    [ Db.text channel; Db.real since; Db.real through ]

let coming db ~channel ~now =
  found db "channel = ? AND slot_end > ? ORDER BY slot_start LIMIT ?"
    [ Db.text channel; Db.real now; Db.number most_coming ]

(* The records narrow what the laws then judge. *)
let judged law shifts = List.filter (fun kept -> law kept.shift) shifts

let outstanding db ~now =
  let now = Instant.second now in
  Result.map (judged (Laws.outstanding now))
    (found db "slot_end > ? ORDER BY slot_start, channel" [ Db.number now ])

let ended db ~channel ~at =
  found db
    "channel = ? AND status = ? AND updated_at = ? \
     AND EXISTS (SELECT 1 FROM shift_airtime a WHERE a.shift_id = shifts.id) ORDER BY slot_start"
    [ Db.text channel; status Laws.Completed; Db.real at ]

let on_duty db ~host ~now =
  let now = Instant.second now in
  let* there = found db "host = ? AND slot_start <= ? AND slot_end > ? ORDER BY slot_start DESC, channel"
      [ Db.text host; Db.number now; Db.number now ] in
  Ok (List.nth_opt (judged (Laws.on_duty now) there) 0)

let on_air_channels db =
  Database.rows db "SELECT DISTINCT channel FROM shifts WHERE status = ? ORDER BY channel" [ status Laws.On_air ]
    (fun row -> Db.text_at row 0)

(* Radio_shifts_laws.the_presenters_own_hours_are_enough. *)
let hours db (wanted : Laws.shift) =
  let* there = found db "host = ? AND slot_start < ? AND slot_end > ? ORDER BY slot_start, channel"
      [ Db.text wanted.sh_host; Db.number wanted.sh_end; Db.number wanted.sh_start ] in
  Ok (List.map (fun kept -> kept.shift) there)

let in_the_way db ?(among = fun _ -> true) ~host ~channel ~start ~until () =
  let* wanted = shift ~channel ~start ~until ~title:"" ~host ~status:Laws.Committed ~roster:false ~note:"" in
  let* hours = hours db wanted in
  Ok (Laws.elsewhere (List.filter among hours) wanted)

let programme db id =
  let* last = Database.rows db "SELECT programme_key FROM shift_airtime WHERE shift_id = ? ORDER BY seq DESC LIMIT 1"
      [ Db.text id ] (fun row -> Db.text_at row 0) in
  Ok (List.nth_opt last 0)

let held_by db kept host ~at ~planned =
  let shift = kept.shift in
  let* tn_before =
    Database.rows db "SELECT status, updated_at FROM shift_history WHERE channel = ? AND slot_start = ? AND id = ?"
      [ Db.text shift.sh_channel; Db.number shift.sh_start; Db.text shift.sh_id ]
      (fun row ->
        let* ps_status = status_at row 0 in
        let* since = Db.real_at row 1 in
        Ok { Laws.ps_status; ps_since = Instant.parts since }) in
  let* observed = Database.rows db "SELECT MIN(observed_at) FROM shift_airtime WHERE shift_id = ?"
      [ Db.text shift.sh_id ] (fun row -> Radio_store_column.real_or_null_at row 0) in
  let* observed = Db.only observed in
  Ok (Laws.held_at host (Instant.parts at) planned
        { tn_shift = shift; tn_booked = Option.is_some kept.booking; tn_created = Instant.parts kept.created_at;
          tn_updated = Instant.parts kept.updated_at; tn_before; tn_observed = Option.map Instant.parts observed })

let before db (shift : Laws.shift) =
  Database.rows db
    "SELECT id, slot_end, show_title, host, status, roster_managed FROM shift_history \
     WHERE channel = ? AND slot_start = ? ORDER BY seq DESC"
    [ Db.text shift.sh_channel; Db.number shift.sh_start ]
    (fun row ->
      let* sh_id = Db.text_at row 0 in
      let* sh_end = Db.number_at row 1 in
      let* sh_title = Db.text_at row 2 in
      let* sh_host = Db.text_at row 3 in
      let* sh_status = status_at row 4 in
      let* sh_roster = Column.flag_at row 5 in
      Ok { shift with sh_id; sh_end; sh_title; sh_host; sh_status; sh_roster; sh_note = "" })

let released_by db shift host = Result.map (Laws.released host shift) (before db shift)

(* -- The words on the air. A programme's words are those that started after one
   number of the playout ledger and up to another, so that a corrected clock
   cannot mix two programmes. -- *)

let last_start = "(SELECT COALESCE(MAX(start_seq), 0) FROM segments WHERE start_seq > 0)"
let done_ result = Result.map (fun (_ : int) -> ()) result

let end_words db id =
  done_
    (Database.change db
       (Printf.sprintf
          "UPDATE shift_airtime SET through_start_seq = %s WHERE shift_id = ? AND through_start_seq IS NULL" last_start)
       [ Db.text id ])

(* What is on the air when a programme enters may already be its own. *)
let close_words db channel ~entering =
  done_
    (Database.change db
       "INSERT INTO meta(key, value) SELECT ?4, start_seq FROM segments \
        WHERE channel = ?1 AND start_seq > 0 AND (?2 IS NULL OR programme_key IS NOT ?2) \
        AND id = (SELECT json_extract(value, '$[0]') FROM meta WHERE key = ?3) \
        ON CONFLICT(key) DO UPDATE SET value = excluded.value"
       [ Db.text channel; Db.text_or_null entering; Db.text (Radio_store_key.last_started channel);
         Db.text (Radio_store_key.closed_lines channel) ])

let close_channel db channel ~now =
  let* () = close_words db channel ~entering:None in
  let* on_air = found (Database.reading db) "channel = ? AND status = ?" [ Db.text channel; status Laws.On_air ] in
  let* () = Masc_result_list.iter (fun kept -> end_words db kept.shift.sh_id) on_air in
  (* Two pieces can have started at the same instant of a clock that was set back. *)
  done_
    (Database.change db
       "INSERT INTO channel_closures(channel, closed_at, segment_id) SELECT channel, ?2, id FROM segments \
        WHERE channel = ?1 AND started_at = \
        (SELECT MAX(started_at) FROM segments WHERE channel = ?1 AND started_at <= ?2) ON CONFLICT DO NOTHING"
       [ Db.text channel; Db.real now ])

let last_noted db id =
  let* last =
    Database.rows db
      "SELECT programme_key, through_start_seq IS NULL FROM shift_airtime WHERE shift_id = ? ORDER BY seq DESC LIMIT 1"
      [ Db.text id ]
      (fun row ->
        let* nt_key = Db.text_at row 0 in
        let* nt_open = Column.flag_at row 1 in
        Ok { Laws.nt_key; nt_open }) in
  Ok (List.nth_opt last 0)

let observe db id ~programme ~now =
  let reading = Database.reading db in
  let* kept = find reading id in
  let* last = last_noted reading id in
  match kept with
  | Some { shift; _ } when Laws.observes (Instant.second now) programme last shift ->
    let* () =
      done_
        (Database.change db
           (Printf.sprintf
              "INSERT INTO shift_airtime(shift_id, channel, observed_at, programme_key, after_start_seq) \
               VALUES(?, ?, ?, ?, %s)" last_start)
           [ Db.text id; Db.text shift.sh_channel; Db.real now; Db.text programme ]) in
    close_words db shift.sh_channel ~entering:(Some programme)
  | Some _ | None -> Ok ()

(* -- Changes. -- *)

let write db (shift : Laws.shift) ~at =
  done_
    (Database.change db "UPDATE shifts SET status = ?, note = ?, roster_managed = ?, updated_at = ? WHERE id = ?"
       [ status shift.sh_status; Db.text shift.sh_note; Column.flag shift.sh_roster; Db.real at; Db.text shift.sh_id ])

let change db (was : Laws.shift) (shift : Laws.shift) ~at =
  let* aired = programme (Database.reading db) shift.sh_id in
  match Laws.follows was.sh_status shift.sh_status (Option.is_some aired), aired with
  | Laws.Nothing, _ | Laws.Resumes_its_programme, None -> write db shift ~at
  | Laws.Ends_its_words, _ ->
    let* () = write db shift ~at in
    end_words db shift.sh_id
  | Laws.Resumes_its_programme, Some programme ->
    let* () = write db shift ~at in
    observe db shift.sh_id ~programme ~now:at
  | Laws.Closes_its_channel, _ ->
    (* It ends the words of the shifts that are on the air, so this one still is. *)
    let* () = close_channel db shift.sh_channel ~now:at in
    write db shift ~at

let assign db (shift : Laws.shift) ~continues ~at =
  let booking = if shift.sh_roster || continues then None else Some shift.sh_id in
  done_
    (Database.change db
       "INSERT INTO shifts(id, channel, slot_start, slot_end, show_title, host, status, note, roster_managed, \
        programme_booking_id, breaks_delivered, missed_breaks, last_checkin_at, created_at, updated_at) \
        VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, 0, 0, NULL, ?11, ?11) \
        ON CONFLICT(channel, slot_start) DO UPDATE SET id = excluded.id, slot_end = excluded.slot_end, \
        show_title = excluded.show_title, host = excluded.host, status = excluded.status, note = excluded.note, \
        roster_managed = excluded.roster_managed, programme_booking_id = excluded.programme_booking_id, \
        breaks_delivered = 0, missed_breaks = 0, last_checkin_at = NULL, created_at = excluded.created_at, \
        updated_at = excluded.updated_at"
       [ Db.text shift.sh_id; Db.text shift.sh_channel; Db.number shift.sh_start; Db.number shift.sh_end;
         Db.text shift.sh_title; Db.text shift.sh_host; status shift.sh_status; Db.text shift.sh_note;
         Column.flag shift.sh_roster; Db.text_or_null booking; Db.real at ])

let there kept = Option.to_result kept ~none:"there is no such shift"

let busy (other : Laws.shift) =
  Error (Printf.sprintf "%s has a shift on %s at that time" other.sh_host other.sh_channel)

type booking = { kept : kept; written : bool }

let book_with_effect db (asked : Laws.shift) ~continues ~at =
  let reading = Database.reading db in
  let place () = at_place reading ~channel:asked.sh_channel ~start:asked.sh_start in
  let* known = place () in
  let* hours = hours reading asked in
  let* id = Database.fresh_id db in
  let saved result =
    let* () = result in
    let+ kept = Result.bind (place ()) there in
    { kept; written = true } in
  match Laws.booked hours (Option.map (fun kept -> kept.shift) known) { asked with sh_id = id } with
  | Laws.Refused other -> busy other
  | Laws.Known _ ->
    let+ kept = there known in
    { kept; written = false }
  | Laws.Confirmed (was, shift) -> saved (change db was shift ~at)
  | Laws.Assigned shift -> saved (assign db shift ~continues ~at)

let book db asked ~continues ~at =
  let+ result = book_with_effect db asked ~continues ~at in
  result.kept

let move db id status ~by ~note ~at =
  let reading = Database.reading db in
  let* note = match note with
    | None | Some "" -> Ok None
    | Some note -> Result.map Option.some (a_note note) in
  let* { shift = was; _ } = Result.bind (find reading id) there in
  let* hours = hours reading was in
  let* () =
    match Laws.moved hours by status note was with
    | Laws.Not_theirs -> Error (Printf.sprintf "the shift is of %s" was.sh_host)
    | Laws.Busy other -> busy other
    | Laws.Moved shift -> change db was shift ~at in
  Result.bind (find reading id) there

let complete db ~channel ~now =
  let second = Instant.second now in
  let held = List.filter Laws.holds statuses in
  let* there =
    found (Database.reading db)
      (Printf.sprintf "channel = ? AND slot_end <= ? AND status IN (%s) ORDER BY slot_start"
         (String.concat ", " (List.map (fun _ -> "?") held)))
      (Db.text channel :: Db.number second :: List.map status held) in
  let over = judged (Laws.over second) there in
  let* () =
    Masc_result_list.iter (fun { shift; _ } ->
      change db shift (Laws.with_status Laws.Completed None shift) ~at:now) over in
  Ok (List.length over)

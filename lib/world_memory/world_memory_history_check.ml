open Result.Syntax
open World_memory_types

type archived =
  { position : int
  ; revision : int
  ; text : string
  ; scope : string
  ; lifecycle : string
  }

type witness =
  { seq : int
  ; present : archived option
  ; previous_scope : Sqlite3.Data.t
  ; at : float
  ; actor : string
  ; action : string
  ; earlier : archived option
  }

let witness stmt =
  let number = Sqlite3.column_int stmt and text = Sqlite3.column_text stmt in
  let row i =
    if Sqlite3.column stmt i = Sqlite3.Data.NULL then None
    else Some { position = number i; revision = number (i + 1); text = text (i + 2);
                scope = text (i + 3); lifecycle = text (i + 4) }
  in
  { seq = number 0; present = row 1; previous_scope = Sqlite3.column stmt 6
  ; at = Sqlite3.column_double stmt 7; actor = text 8; action = text 9; earlier = row 10 }
;;

(* Both point lookups use (fact_id, seq). A previous public row is evidence only
   when its revision is the immediately preceding one. *)
let read_witnesses db ~from_seq =
  World_memory_db.Sql.rows db ~operation:"read the kept versions of changed facts"
    {|SELECT l.seq, h.seq, h.revision, h.claim, h.scope, h.lifecycle,
             h.previous_scope, h.recorded_at, h.actor, h.action,
             p.seq, p.revision, p.claim, p.scope, p.lifecycle
      FROM world_change_log l
      LEFT JOIN world_fact_history h ON h.fact_id = l.target_id AND h.seq = l.seq
      LEFT JOIN world_fact_history p ON p.fact_id = l.target_id AND p.seq = (
        SELECT MAX(old.seq) FROM world_fact_history old
        WHERE old.fact_id = l.target_id AND old.seq < l.seq)
      WHERE l.seq >= ?1 AND l.kind IN (?2, ?3)|}
    [ World_memory_db.int from_seq
    ; Sqlite3.Data.TEXT (change_event_kind_to_string Fact_upserted)
    ; Sqlite3.Data.TEXT (change_event_kind_to_string Fact_lifecycle_changed)
    ]
    (fun stmt -> Ok (witness stmt))
;;

let matches archived version =
  archived.revision = version.version_revision
  && String.equal archived.text version.version_text
  && String.equal archived.scope (scope_to_string version.version_scope)
  && String.equal archived.lifecycle (lifecycle_to_string version.version_lifecycle)
;;

module Disputed = Set.Make (String)
module By_seq = Map.Make (Int)
module By_id = Set_util.StringMap

type t =
  { complete : bool
  ; inconsistent : Disputed.t
  ; prior : (int * fact_version) option By_seq.t By_id.t
  }
let complete t = t.complete
let disputed t (event : change_event) = Disputed.mem event.target_id t.inconsistent

(* Every write after a retained edge belongs to the same retained suffix.
   Index the previous version from the existing two-sided check. Index a
   missing predecessor too, so lookup cannot skip a gap to a later edit. *)
let version_before t ~before (fact : world_fact) =
  if fact.created_seq >= before || Disputed.mem fact.fact_id t.inconsistent
     || is_private_scope fact.scope then None
  else if fact.updated_seq < before then Some (fact_version fact)
  else
    let open Option.Syntax in
    let* changes = By_id.find_opt fact.fact_id t.prior in
    let* _, prior = By_seq.find_first_opt (fun seq -> seq > before) changes in
    let* position, version = prior in
    if position >= before || is_private_scope version.version_scope then None
    else Some version
;;

let check ~facts ~(events : change_event list) ~first ~next_seq ~witnesses =
  let complete = ref (next_seq - 1 = World_memory_change_log.head events) in
  let inconsistent = ref Disputed.empty in
  let prior = ref By_id.empty in
  let index (event : change_event) version =
    prior := By_id.update event.target_id (fun previous ->
      Some (By_seq.add event.seq version (Option.value previous ~default:By_seq.empty))) !prior
  in
  let dispute id =
    complete := false;
    inconsistent := Disputed.add id !inconsistent
  in
  let versions = Hashtbl.create (List.length events) in
  let archive = Hashtbl.create (List.length events) in
  List.iter (fun w -> Hashtbl.replace archive w.seq w) witnesses;
  let check_fact (event : change_event) previous current =
    let id = event.target_id in
    let recorded = Hashtbl.find_opt archive event.seq in
    index event
      (match previous, Option.bind recorded (fun row -> row.earlier) with
       | Some version, Some archived
         when current.version_revision = version.version_revision + 1
              && matches archived version -> Some (archived.position, version)
       | _ -> None);
    let previous_scope = Option.map (fun p -> p.version_scope) previous in
    let public =
      World_memory_fact_history.is_public ~scope:current.version_scope ~previous_scope
    in
    (match recorded with
     | None -> complete := false
     | Some row ->
       match row.present with
       | None -> if public then complete := false
       | Some entry ->
         let scope = Sqlite3.Data.opt_text (Option.map scope_to_string previous_scope) in
         if not public || not (matches entry current) || row.previous_scope <> scope
         then dispute id;
         let action =
           World_memory_fact_history.(
             action ~previous_scope current.version_lifecycle |> action_to_string)
         in
         if not (Float.is_finite row.at && Float.equal row.at event.recorded_at
                 && String.equal event.actor row.actor && String.equal action row.action)
         then complete := false);
    (* The retained predecessor includes private changes which have no
       public archive row. Never skip over such a change to borrow an
       older public version. *)
    (match Hashtbl.find_opt versions id, previous with
     | Some (_, prior), Some p -> if prior <> p then dispute id
     | Some _, None -> dispute id
     | None, None ->
       if Option.is_some (Option.bind recorded (fun r -> r.earlier)) then dispute id
     | None, Some p ->
       match Option.bind recorded (fun r -> r.earlier) with
       | Some older when older.revision = p.version_revision ->
         if older.position >= first || not (matches older p) then dispute id
       | Some _ | None -> complete := false);
    Hashtbl.replace versions id (event.seq, current)
  in
  List.iter (fun (event : change_event) ->
    match event.kind, event.evidence with
    | (Fact_upserted | Fact_lifecycle_changed), Some (Fact_written {previous; current}) ->
      check_fact event previous current
    | (Fact_upserted | Fact_lifecycle_changed), (None | Some (Edge_written _)) ->
      index event None;
      complete := false
    | (Edge_added | Index_upserted | Digest_committed), _ -> ()) events;
  List.iter (fun (fact : world_fact) ->
    match Hashtbl.find_opt versions fact.fact_id with
    | Some (seq, recorded) ->
      if seq <> fact.updated_seq || recorded <> fact_version fact then dispute fact.fact_id;
      Hashtbl.remove versions fact.fact_id
    | None ->
      if fact.updated_seq >= first then complete := false) facts;
  Hashtbl.iter (fun id _ -> dispute id) versions;
  { complete = !complete; inconsistent = !inconsistent; prior = !prior }
;;

let on_db db ~facts ~(events : change_event list) =
  match events with
  | [] -> Ok { complete = false; inconsistent = Disputed.empty; prior = By_id.empty }
  | { seq = first; _ } :: _ ->
    let* next_seq = World_memory_db.cursor db in
    let+ witnesses = read_witnesses db ~from_seq:first in
    check ~facts ~events ~first ~next_seq ~witnesses
;;

open Result.Syntax
open Patchbay_json
module FC = Patchbay_first_class

type receiver =
  | Keeper of { name : string; wake : Patchbay_first_class.wake_mode }
  | Addon_refresh of { run_id : string; installation_id : string }
  | Addon_act of {
      run_id : string;
      installation_id : string;
      action_id : string;
    }
  | Panel of { preset : Patchbay_first_class.slug }
  | Walk of { walk_id : Patchbay_first_class.slug }
  | Connector_turn of { keeper : string }
  | Connector_reply of { keeper : string }
  | Tool_run of { keeper : string }
  | Cable_end of Patchbay_first_class.in_jack

type not_delivered =
  | Keeper_absent
  | Operator_patch_required
  | Owner_mismatch
  | Patch_owner_inactive
  | Addon_not_live
  | Addon_ambiguous
  | Goal_links_unread
  | No_group_member
  | Self_running_loop
  | No_pointer
  | Group_members_unread
  | Keeper_owner_unread
  | Quorum_short
  | Gate_unread
  | Gate_shut
  | Writer_filtered
[@@deriving enumerate]

type outcome =
  | Delivered of { row_id : string option }
  | Already_held of { row_id : string }
  | Refused of { detail : string }
  | Not_delivered of not_delivered

type routing = {
  at : float;
  envelope : Patchbay_signal.trigger_envelope;
  receiver : receiver;
  origin_turn_ref : Shared_types.Turn_ref.t option;
}

type t = {
  at : float;
  patch_id : string;
  patch_revision : Agent_core_sha256.t option;
  cable_id : string;
  ends : Patchbay_signal.cable_ends;
  envelope : Patchbay_signal.trigger_envelope;
  receiver : receiver;
  outcome : outcome;
  origin_turn_ref : Shared_types.Turn_ref.t option;
}

(* --- The stored line --- *)

let kind name = ("kind", `String name)

let receiver_to_yojson : receiver -> Yojson.Safe.t = function
  | Keeper { name; wake } ->
      `Assoc
        [
          kind "keeper";
          ("name", `String name);
          ("wake", `String (Patchbay_first_class.wake_mode_to_string wake));
        ]
  | Addon_refresh { run_id; installation_id } ->
      `Assoc
        [
          kind "addon_refresh";
          ("run_id", `String run_id);
          ("installation_id", `String installation_id);
        ]
  | Addon_act { run_id; installation_id; action_id } ->
      `Assoc
        [
          kind "addon_act";
          ("run_id", `String run_id);
          ("installation_id", `String installation_id);
          ("action_id", `String action_id);
        ]
  | Panel { preset } ->
      `Assoc
        [
          kind "panel";
          ("preset", `String (Patchbay_first_class.slug_to_string preset));
        ]
  | Walk { walk_id } ->
      `Assoc
        [
          kind "walk";
          ("walk_id", `String (Patchbay_first_class.slug_to_string walk_id));
        ]
  | Connector_turn { keeper } ->
      `Assoc [ kind "connector_turn"; ("keeper", `String keeper) ]
  | Connector_reply { keeper } ->
      `Assoc [ kind "connector_reply"; ("keeper", `String keeper) ]
  | Tool_run { keeper } ->
      `Assoc [ kind "tool_run"; ("keeper", `String keeper) ]
  | Cable_end jack ->
      `Assoc
        [
          kind "cable_end";
          ("jack", `String (Patchbay_first_class.in_jack_to_string jack));
        ]

let receiver_of_yojson ~ctx j =
  let keeper_alone fields =
    let* () = check_allowed_fields ~ctx ~allowed:[ "kind"; "keeper" ] fields in
    require_non_blank_string ~ctx fields "keeper"
  in
  let* fields = expect_json_assoc ~ctx j in
  let* kind = require_string ~ctx fields "kind" in
  match kind with
  | "keeper" -> (
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "name"; "wake" ] fields
      in
      let* name = require_non_blank_string ~ctx fields "name" in
      let* wake_raw = require_string ~ctx fields "wake" in
      match Patchbay_first_class.wake_mode_of_string wake_raw with
      | Some wake -> Ok (Keeper { name; wake })
      | None -> Error (Printf.sprintf "%s.wake: unknown wake '%s'" ctx wake_raw)
      )
  | "addon_refresh" ->
      let* () =
        check_allowed_fields ~ctx
          ~allowed:[ "kind"; "run_id"; "installation_id" ]
          fields
      in
      let* run_id = require_non_blank_string ~ctx fields "run_id" in
      let+ installation_id =
        require_non_blank_string ~ctx fields "installation_id"
      in
      Addon_refresh { run_id; installation_id }
  | "addon_act" ->
      let* () =
        check_allowed_fields ~ctx
          ~allowed:[ "kind"; "run_id"; "installation_id"; "action_id" ]
          fields
      in
      let* run_id = require_non_blank_string ~ctx fields "run_id" in
      let* installation_id =
        require_non_blank_string ~ctx fields "installation_id"
      in
      let+ action_id = require_non_blank_string ~ctx fields "action_id" in
      Addon_act { run_id; installation_id; action_id }
  | "panel" -> (
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "preset" ] fields
      in
      let* raw = require_string ~ctx fields "preset" in
      match Patchbay_first_class.validate_slug raw with
      | Ok preset -> Ok (Panel { preset })
      | Error detail -> Error (Printf.sprintf "%s.preset: %s" ctx detail))
  | "walk" -> (
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "walk_id" ] fields
      in
      let* raw = require_string ~ctx fields "walk_id" in
      match Patchbay_first_class.validate_slug raw with
      | Ok walk_id -> Ok (Walk { walk_id })
      | Error detail -> Error (Printf.sprintf "%s.walk_id: %s" ctx detail))
  | "connector_turn" ->
      let+ keeper = keeper_alone fields in
      Connector_turn { keeper }
  | "connector_reply" ->
      let+ keeper = keeper_alone fields in
      Connector_reply { keeper }
  | "tool_run" ->
      let+ keeper = keeper_alone fields in
      Tool_run { keeper }
  | "cable_end" -> (
      let* () = check_allowed_fields ~ctx ~allowed:[ "kind"; "jack" ] fields in
      let* raw = require_string ~ctx fields "jack" in
      match Patchbay_first_class.parse_in_jack raw with
      | Ok jack -> Ok (Cable_end jack)
      | Error detail -> Error (Printf.sprintf "%s.jack: %s" ctx detail))
  | other -> Error (Printf.sprintf "%s.kind: unknown receiver '%s'" ctx other)

let not_delivered_to_string = function
  | Keeper_absent -> "keeper_absent"
  | Operator_patch_required -> "operator_patch_required"
  | Owner_mismatch -> "owner_mismatch"
  | Patch_owner_inactive -> "patch_owner_inactive"
  | Addon_not_live -> "addon_not_live"
  | Addon_ambiguous -> "addon_ambiguous"
  | Goal_links_unread -> "goal_links_unread"
  | No_group_member -> "no_group_member"
  | Self_running_loop -> "self_running_loop"
  | No_pointer -> "no_pointer"
  | Group_members_unread -> "group_members_unread"
  | Keeper_owner_unread -> "keeper_owner_unread"
  | Quorum_short -> "quorum_short"
  | Gate_unread -> "gate_unread"
  | Gate_shut -> "gate_shut"
  | Writer_filtered -> "writer_filtered"

let not_delivered_of_string raw =
  List.find_opt
    (fun reason -> String.equal (not_delivered_to_string reason) raw)
    all_of_not_delivered

let outcome_to_yojson : outcome -> Yojson.Safe.t = function
  | Delivered { row_id } ->
      `Assoc
        [
          kind "delivered";
          ( "row_id",
            match row_id with
            | None -> `Null
            | Some id -> `String id );
        ]
  | Already_held { row_id } ->
      `Assoc [ kind "already_held"; ("row_id", `String row_id) ]
  | Refused { detail } -> `Assoc [ kind "refused"; ("detail", `String detail) ]
  | Not_delivered reason ->
      `Assoc
        [
          kind "not_delivered";
          ("reason", `String (not_delivered_to_string reason));
        ]

let outcome_of_yojson ~ctx j =
  let* fields = expect_json_assoc ~ctx j in
  let* kind = require_string ~ctx fields "kind" in
  match kind with
  | "delivered" ->
      let* () = check_allowed_fields ~ctx ~allowed:[ "kind"; "row_id" ] fields in
      let+ row_id = require_non_blank_string_opt ~ctx fields "row_id" in
      Delivered { row_id }
  | "already_held" ->
      let* () = check_allowed_fields ~ctx ~allowed:[ "kind"; "row_id" ] fields in
      let+ row_id = require_non_blank_string ~ctx fields "row_id" in
      Already_held { row_id }
  | "refused" ->
      let* () = check_allowed_fields ~ctx ~allowed:[ "kind"; "detail" ] fields in
      let+ detail = require_string ~ctx fields "detail" in
      Refused { detail }
  | "not_delivered" -> (
      let* () = check_allowed_fields ~ctx ~allowed:[ "kind"; "reason" ] fields in
      let* raw = require_string ~ctx fields "reason" in
      match not_delivered_of_string raw with
      | Some reason -> Ok (Not_delivered reason)
      | None -> Error (Printf.sprintf "%s.reason: unknown reason '%s'" ctx raw))
  | other -> Error (Printf.sprintf "%s.kind: unknown outcome '%s'" ctx other)

let to_yojson (line : t) : Yojson.Safe.t =
  let base =
    [
      ("at", `Float line.at);
      ("patch_id", `String line.patch_id);
      ("cable_id", `String line.cable_id);
      ("from", `String (FC.out_jack_to_string line.ends.from_end));
      ("to", `String (FC.in_jack_to_string line.ends.to_end));
      ("event", envelope_to_yojson line.envelope);
      ("receiver", receiver_to_yojson line.receiver);
      ("outcome", outcome_to_yojson line.outcome);
    ]
  in
  let origin_field =
    match line.origin_turn_ref with
    | None -> []
    | Some turn_ref ->
        [ ("origin_turn_ref", Shared_types.Turn_ref.to_yojson turn_ref) ]
  in
  let revision_field =
    match line.patch_revision with
    | None -> []
    | Some revision -> [ ("patch_revision", `String (Agent_core_sha256.to_hex revision)) ]
  in
  `Assoc (base @ revision_field @ origin_field)

let routing_and_fields j =
  let ctx = "passage" in
  let* fields = expect_json_assoc ~ctx j in
  let* () =
    check_allowed_fields ~ctx
      ~allowed:
        [
          "at"; "patch_id"; "cable_id"; "from"; "to"; "event"; "receiver";
          "outcome"; "origin_turn_ref"; "patch_revision";
        ]
      fields
  in
  let* at_opt = require_float_opt ~ctx fields "at" in
  let* at =
    match at_opt with
    | Some at -> Ok at
    | None -> Error (ctx ^ ".at: must not be null")
  in
  let* event = require_field ~ctx fields "event" in
  let* envelope = envelope_of_yojson ~ctx:(ctx ^ ".event") event in
  let* receiver = require_field ~ctx fields "receiver" in
  let* receiver = receiver_of_yojson ~ctx:(ctx ^ ".receiver") receiver in
  let+ origin_turn_ref =
    match List.assoc_opt "origin_turn_ref" fields with
    | None | Some `Null -> Ok None
    | Some value ->
        Shared_types.Turn_ref.of_yojson value
        |> Result.map Option.some
        |> Result.map_error (fun detail ->
               Printf.sprintf "%s.origin_turn_ref: %s" ctx detail)
  in
  ({ at; envelope; receiver; origin_turn_ref } : routing), fields

let routing_of_yojson j = Result.map fst (routing_and_fields j)

let of_yojson j =
  let ctx = "passage" in
  let* route, fields = routing_and_fields j in
  let* patch_id = require_patch_id ~ctx fields "patch_id" in
  let* patch_revision =
    match List.assoc_opt "patch_revision" fields with
    | None -> Ok None
    | Some _ ->
        let* raw = require_string ~ctx fields "patch_revision" in
        Agent_core_sha256.of_hex raw
        |> Result.map Option.some
        |> Result.map_error (fun why ->
               Printf.sprintf "%s.patch_revision: %s" ctx
                 (Agent_core_sha256.hex_error_to_string why))
  in
  let* cable_id = require_non_blank_string ~ctx fields "cable_id" in
  let* from_raw = require_string ~ctx fields "from" in
  let* from_end =
    Result.map_error
      (fun detail -> Printf.sprintf "%s.from: %s" ctx detail)
      (FC.parse_out_jack from_raw)
  in
  let* to_raw = require_string ~ctx fields "to" in
  let* to_end =
    Result.map_error
      (fun detail -> Printf.sprintf "%s.to: %s" ctx detail)
      (FC.parse_in_jack to_raw)
  in
  let* outcome = require_field ~ctx fields "outcome" in
  let+ outcome = outcome_of_yojson ~ctx:(ctx ^ ".outcome") outcome in
  {
    at = route.at;
    patch_id;
    patch_revision;
    cable_id;
    ends = { Patchbay_signal.from_end; to_end };
    envelope = route.envelope;
    receiver = route.receiver;
    outcome;
    origin_turn_ref = route.origin_turn_ref;
  }

(* --- Counting lines --- *)

type undelivered =
  | Receiver_refused
  | Withheld of not_delivered
[@@deriving enumerate]

(* The place of a reason in [all_of_undelivered]. *)
let undelivered_rank = function
  | Receiver_refused -> 0
  | Withheld Keeper_absent -> 1
  | Withheld Operator_patch_required -> 2
  | Withheld Owner_mismatch -> 3
  | Withheld Patch_owner_inactive -> 4
  | Withheld Addon_not_live -> 5
  | Withheld Addon_ambiguous -> 6
  | Withheld Goal_links_unread -> 7
  | Withheld No_group_member -> 8
  | Withheld Self_running_loop -> 9
  | Withheld No_pointer -> 10
  | Withheld Group_members_unread -> 11
  | Withheld Keeper_owner_unread -> 12
  | Withheld Quorum_short -> 13
  | Withheld Gate_unread -> 14
  | Withheld Gate_shut -> 15
  | Withheld Writer_filtered -> 16

let equal_undelivered a b =
  Int.equal (undelivered_rank a) (undelivered_rank b)

let undelivered_of_outcome = function
  | Delivered _ | Already_held _ -> None
  | Refused _ -> Some Receiver_refused
  | Not_delivered reason -> Some (Withheld reason)

module Pair = struct
  type t = string * string

  let compare (a1, a2) (b1, b2) =
    match String.compare a1 b1 with
    | 0 -> String.compare a2 b2
    | order -> order
end

module Cable_map = Map.Make (Pair)

type undelivered_count = {
  reason : undelivered;
  lines : int;
  newest_at : float;
}

type tally = {
  total : int;
  last_delivered : (float * string) option;
  undelivered : undelivered_count list;
  row_keepers : string list;
}

let empty_tally =
  {
    total = 0;
    last_delivered = None;
    undelivered = [];
    row_keepers = [];
  }

(* The later of two deliveries. Two at one instant are told apart by the
   subject, so the answer does not depend on which was given first. *)
let newer_delivery a b =
  match (a, b) with
  | None, other | other, None -> other
  | Some (at_a, subject_a), Some (at_b, subject_b) ->
      if at_b > at_a then b
      else if Float.equal at_a at_b && String.compare subject_b subject_a > 0
      then b
      else a

let add_undelivered counts (added : undelivered_count) =
  let rec place = function
    | [] -> [ added ]
    | (head : undelivered_count) :: rest ->
        let order =
          Int.compare (undelivered_rank head.reason)
            (undelivered_rank added.reason)
        in
        if order = 0 then
          {
            head with
            lines = head.lines + added.lines;
            newest_at = Float.max head.newest_at added.newest_at;
          }
          :: rest
        else if order > 0 then added :: head :: rest
        else head :: place rest
  in
  place counts

let merge_tally a b =
  {
    total = a.total + b.total;
    last_delivered = newer_delivery a.last_delivered b.last_delivered;
    undelivered = List.fold_left add_undelivered a.undelivered b.undelivered;
    row_keepers =
      List.sort_uniq String.compare (List.rev_append a.row_keepers b.row_keepers);
  }

let delivered_row (line : t) =
  match (line.receiver, line.outcome) with
  | Keeper { name; wake = _ }, Delivered _ -> Some (name, line.envelope.event_id)
  | Keeper _, (Already_held _ | Refused _ | Not_delivered _)
  | ( ( Addon_refresh _ | Addon_act _ | Panel _ | Walk _ | Connector_turn _
      | Connector_reply _ | Tool_run _ | Cable_end _ ),
      (Delivered _ | Already_held _ | Refused _ | Not_delivered _) ) ->
      None

let tally_of_line (line : t) =
  let one_line = { empty_tally with total = 1 } in
  let undelivered reason =
    {
      one_line with
      undelivered = [ { reason; lines = 1; newest_at = line.at } ];
    }
  in
  match line.outcome with
  | Delivered _ ->
      {
        one_line with
        last_delivered = Some (line.at, line.envelope.subject_key);
        row_keepers = Option.to_list (Option.map fst (delivered_row line));
      }
  | Already_held _ -> one_line
  | Refused _ -> undelivered Receiver_refused
  | Not_delivered reason -> undelivered (Withheld reason)

(* --- The cable a line is of --- *)

(* A cable id names whichever cable holds it: an end of a cable can be moved,
   and a removed cable's id can be given to a new one. A line carries the two
   jacks its cable joined when it was written. What is counted under one id
   is kept apart by those, and a cable is given what was written with its own
   ends. *)

let add_at_ends ~merge held ends added =
  let rec place = function
    | [] -> [ (ends, added) ]
    | ((held_ends, held_value) as entry) :: rest ->
        if Patchbay_signal.equal_cable_ends held_ends ends then
          (held_ends, merge held_value added) :: rest
        else entry :: place rest
  in
  place held

let find_at_ends held ends =
  List.find_map
    (fun (held_ends, value) ->
      if Patchbay_signal.equal_cable_ends held_ends ends then Some value
      else None)
    held

let under by_cable ~patch_id ~cable_id =
  Option.value (Cable_map.find_opt (patch_id, cable_id) by_cable) ~default:[]

let add_line ~merge by_cable (line : t) added =
  Cable_map.update
    (line.patch_id, line.cable_id)
    (fun held ->
      Some
        (add_at_ends ~merge (Option.value held ~default:[]) line.ends added))
    by_cable

let union_at_ends ~merge a b =
  Cable_map.union
    (fun _ held added ->
      Some
        (List.fold_left
           (fun held (ends, value) -> add_at_ends ~merge held ends value)
           held added))
    a b

type tallies = (Patchbay_signal.cable_ends * tally) list Cable_map.t

let no_tallies = Cable_map.empty

let tally_line tallies line =
  add_line ~merge:merge_tally tallies line (tally_of_line line)

let merge_tallies a b = union_at_ends ~merge:merge_tally a b

let sum_tallies = function
  | [] -> None
  | first :: rest -> Some (List.fold_left merge_tally first rest)

let tally_at tallies ~patch_id ~cable_id ~ends =
  find_at_ends (under tallies ~patch_id ~cable_id) ends

let tally_of tallies ~patch_id (cable : Patchbay_signal.cable) =
  tally_at tallies ~patch_id ~cable_id:cable.id
    ~ends:(Patchbay_signal.ends_of_cable cable)

let tally_under tallies ~patch_id ~cable_id =
  sum_tallies (List.map snd (under tallies ~patch_id ~cable_id))

let row_keepers tallies =
  List.sort_uniq String.compare
    (Cable_map.fold
       (fun _ by_ends names ->
         List.fold_left
           (fun names ((_ : Patchbay_signal.cable_ends), (tally : tally)) ->
             List.rev_append tally.row_keepers names)
           names by_ends)
       tallies [])

(* --- Deliveries by half hour --- *)

module Slot_map = Map.Make (Int)

type slot_counts =
  (Patchbay_signal.cable_ends * int Slot_map.t) list Cable_map.t

let no_slot_counts = Cable_map.empty

let add_slots a b = Slot_map.union (fun _ held added -> Some (held + added)) a b

let count_slot counts (line : t) =
  match line.outcome with
  | Delivered _ ->
      add_line ~merge:add_slots counts line
        (Slot_map.singleton (Half_hour_slots.start_of line.at) 1)
  | Already_held _ | Refused _ | Not_delivered _ -> counts

let merge_slot_counts a b = union_at_ends ~merge:add_slots a b

let slots_of_day counts ~now =
  let first = Half_hour_slots.first_of_day ~now
  and last = Half_hour_slots.start_of now in
  Cable_map.map
    (List.map (fun (ends, slots) ->
         ( ends,
           Slot_map.filter
             (fun starts_at _ -> first <= starts_at && starts_at <= last)
             slots )))
    counts

type delivery_slot = { slot_starts_at : int; slot_delivered : int }

let delivery_slots counts ~patch_id (cable : Patchbay_signal.cable) =
  match
    find_at_ends
      (under counts ~patch_id ~cable_id:cable.id)
      (Patchbay_signal.ends_of_cable cable)
  with
  | None -> []
  | Some slots ->
      List.map
        (fun (slot_starts_at, slot_delivered) ->
          { slot_starts_at; slot_delivered })
        (Slot_map.bindings slots)

(* --- Rows still waiting --- *)

module Row_map = Map.Make (Pair)

type row_cable = {
  row_patch_id : string;
  row_cable_id : string;
  row_ends : Patchbay_signal.cable_ends;
  row_at : float;
}

type delivered_rows = row_cable list Row_map.t

let no_delivered_rows = Row_map.empty

let index_delivered_row rows (line : t) =
  match delivered_row line with
  | None -> rows
  | Some key ->
      let cable =
        {
          row_patch_id = line.patch_id;
          row_cable_id = line.cable_id;
          row_ends = line.ends;
          row_at = line.at;
        }
      in
      Row_map.update key
        (function
          | None -> Some [ cable ]
          | Some cables -> Some (cable :: cables))
        rows

let merge_delivered_rows a b =
  Row_map.union (fun _ held added -> Some (held @ added)) a b

module String_map = Map.Make (String)
module String_set = Set.Make (String)

type delivered_events = String_set.t String_map.t

let no_delivered_events = String_map.empty

let add_delivered_event events (line : t) =
  match delivered_row line with
  | None -> events
  | Some (keeper, event_id) ->
      String_map.update keeper
        (fun ids ->
          Some
            (String_set.add event_id
               (Option.value ids ~default:String_set.empty)))
        events

type queued_row = {
  keeper : string;
  event_id : string;
  arrived_at : float;
  turn_started_at : float option;
}

type turn = { worker : string; started_at : float }
type waiting = { rows : int; oldest_at : float; turns : turn list }

(* A Keeper runs one turn at a time, so two rows one Keeper's turn took name
   the same turn. *)
let merge_turns (a : turn list) (b : turn list) =
  List.sort_uniq
    (fun (a : turn) (b : turn) -> String.compare a.worker b.worker)
    (List.rev_append a b)

let merge_waiting (a : waiting) (b : waiting) =
  {
    rows = a.rows + b.rows;
    oldest_at = Float.min a.oldest_at b.oldest_at;
    turns = merge_turns a.turns b.turns;
  }

(* One row counts once for a cable id, at the earliest line the id has for
   it. *)
let earliest_by_cable cables =
  List.fold_left
    (fun acc (cable : row_cable) ->
      Cable_map.update
        (cable.row_patch_id, cable.row_cable_id)
        (function
          | Some (held : row_cable) when held.row_at <= cable.row_at ->
              Some held
          | Some _ | None -> Some cable)
        acc)
    Cable_map.empty cables

(* The rows waiting under each cable id, apart by the ends of the cable that
   added each. *)
type waitings = (Patchbay_signal.cable_ends * waiting) list Cable_map.t

let no_waiting = Cable_map.empty

let waiting_by_cable rows ~pending =
  let pending =
    List.fold_left
      (fun held (row : queued_row) ->
        Row_map.add (row.keeper, row.event_id) row held)
      Row_map.empty pending
  in
  Row_map.fold
    (fun key (row : queued_row) acc ->
      match Row_map.find_opt key rows with
      | None -> acc
      | Some cables ->
          let turns =
            match row.turn_started_at with
            | None -> []
            | Some started_at -> [ { worker = row.keeper; started_at } ]
          in
          Cable_map.fold
            (fun cable (line : row_cable) acc ->
              Cable_map.update cable
                (fun held ->
                  Some
                    (add_at_ends ~merge:merge_waiting
                       (Option.value held ~default:[])
                       line.row_ends
                       { rows = 1; oldest_at = line.row_at; turns }))
                acc)
            (earliest_by_cable cables) acc)
    pending Cable_map.empty

let waiting_at waitings ~patch_id ~cable_id ~ends =
  find_at_ends (under waitings ~patch_id ~cable_id) ends

let waiting_of waitings ~patch_id (cable : Patchbay_signal.cable) =
  waiting_at waitings ~patch_id ~cable_id:cable.id
    ~ends:(Patchbay_signal.ends_of_cable cable)

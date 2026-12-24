open Masc_tui_core
open Masc_tui_protocol
module String_map = Map.Make (String)
module String_set = Set.Make (String)

(* Only a full answer describes the displayed page and its fleet-wide count. *)
type page =
  | Incomplete
  | Complete of String_set.t
  | Awaiting of Clock.Mono.t

type t = {
  observer_instance_id : string option;
  latest_full : Clock.Mono.t option;
  page : page;
  candle : (Clock.Mono.t * Wire_keepers_roster.candle_observation option) option;
  named : (Clock.Mono.t * Wire_keepers_roster.named_roster_row) String_map.t;
}

let empty =
  {
    observer_instance_id = None;
    latest_full = None;
    page = Incomplete;
    candle = None;
    named = String_map.empty;
  }

let observer_instance_id t = t.observer_instance_id
let candle t = Option.bind t.candle snd

let has_member ~keeper t =
  match t.page with
  | Complete names -> String_set.mem keeper names
  | Incomplete | Awaiting _ -> false

let awaits_roster t =
  match t.page with
  | Awaiting _ -> true
  | Incomplete | Complete _ -> false

let later_time a b = if Clock.Mono.compare a b >= 0 then a else b

let await_roster ~since t =
  let since =
    match t.page with
    | Awaiting at -> later_time since at
    | Complete _ | Incomplete -> since
  in
  let since = match t.candle with Some (at, _) -> later_time since at | None -> since in
  { t with page = Awaiting since; named = String_map.empty }

let started_after ~started_at = function
  | None -> true
  | Some previous -> Clock.Mono.compare started_at previous >= 0

let admits_roster ~started_at t =
  started_after ~started_at t.latest_full
  &&
  match t.page with
  | Awaiting at -> Clock.Mono.compare started_at at >= 0
  | Incomplete | Complete _ -> true

let admits_row ~keeper ~started_at t =
  admits_roster ~started_at t
  && started_after ~started_at (Option.map fst (String_map.find_opt keeper t.named))

let add_row ~keeper ~started_at row t =
  { t with named = String_map.add keeper (started_at, row) t.named }

let installed_row ~keeper ~started_at ~before t =
  before.named != t.named
  &&
  match String_map.find_opt keeper t.named with
  | Some ((at, _) as receipt) ->
      (* Each applied reply installs its own (start, row) binding, even when
         its value and timestamp match. Unrelated reads keep this binding. *)
      Clock.Mono.equal started_at at
      && not
           (Option.exists
              (fun previous -> previous == receipt)
              (String_map.find_opt keeper before.named))
  | None -> false

(* Missing Candle is a different Gate projection from an authorized read of
   an off or disabled ledger. Only a ready ledger supplies keeper balances. *)
type candle_projection = Omitted | Unavailable | Balances

let candle_projection = function
  | None -> Omitted
  | Some (Wire_keepers_roster.Candle_off | Candle_disabled _) -> Unavailable
  | Some (Wire_keepers_roster.Candle_ready _) -> Balances

type candle_reading =
  | Current_projection of t
  | Changed_projection of t
  | Older_projection of Clock.Mono.t

let note_candle ~started_at candle t =
  match t.candle with
  | Some (at, previous) when Clock.Mono.compare at started_at > 0 ->
      if candle_projection previous = candle_projection candle then Current_projection t
      else Older_projection at
  | previous -> (
      let t = { t with candle = Some (started_at, candle) } in
      match previous with
      | Some (_, previous) when candle_projection previous <> candle_projection candle ->
          Changed_projection { t with named = String_map.empty }
      | Some _ | None -> Current_projection t)

let note_roster_candle ~observer_instance_id ~started_at candle t =
  if Option.equal String.equal observer_instance_id t.observer_instance_id then
    note_candle ~started_at candle t
  else
    match t.candle with
    | Some (at, _) when Clock.Mono.compare at started_at > 0 -> Older_projection at
    | None | Some _ -> note_candle ~started_at candle empty

type settled = {
  order : t;
  newer_rows : (string * Wire_keepers_roster.named_roster_row) list;
  newer_row_unlisted : bool;
}

let settle_roster ~observer_instance_id ~started_at ~names ~total t =
  let names = String_set.of_list names in
  let page =
    if total = Some (String_set.cardinal names) then Complete names else Incomplete
  in
  let newer = String_map.filter (fun _ (at, _) -> Clock.Mono.compare at started_at > 0) t.named in
  let named, unlisted = String_map.partition (fun name _ -> String_set.mem name names) newer in
  {
    order = { t with observer_instance_id; latest_full = Some started_at; page; named };
    newer_rows = List.map (fun (keeper, (_, row)) -> (keeper, row)) (String_map.bindings named);
    newer_row_unlisted = not (String_map.is_empty unlisted);
  }

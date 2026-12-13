module Types = Keeper_memory_os_types
module Support = Keeper_memory_os_support_core
module Ids = Set_util.StringSet
module Keys = Set_util.StringMap
module Stock = Memory_balance_laws.Stock
module Opening = Memory_support_laws.Opening
module Seen = Memory_support_laws.Seen
module Frontier = Memory_support_laws.Frontier

type item =
  { id : string
  ; rules : Types.derivation list
  ; digest : string
  ; seen : float
  }

type edit =
  { at : float
  ; move : string Stock.movement
  ; added : item list
  ; removed : (item * string list option) list
  }

type t =
  { ids : Ids.t
  ; size : int
  ; known : (item * float Seen.limit) Keys.t
  ; dependents : Ids.t Keys.t
  }

let empty = { ids = Ids.empty; size = 0; known = Keys.empty; dependents = Keys.empty }
let count s = s.size
let same_ids a b = a.size = b.size && Ids.equal a.ids b.ids
let movement e = e.move
let le (a : float) b = a <= b
let ( let* ) = Option.bind

(* A touch changes last_seen only. Hash the remaining fields with that
   position fixed so a later withdrawal cannot invent a new basis. *)
let item (fact : Types.fact) =
  let payload = Support.fact_payload {fact with last_seen = fact.first_seen} in
  let rules = match fact.basis with Observed _ -> [] | Derived ds -> ds in
  { id = Types.memory_id fact; rules
  ; digest = Agent_core_sha256.(digest_string payload |> to_raw_string)
  ; seen = fact.last_seen }
;;

let edit ~at ~revision effects =
  let effects = Librarian_effects.ordinary_projection effects in
  let loss (fact, (reason : Librarian_effects.removal)) =
    let missing = match reason with
      | Support_lost {missing} -> Some missing
      | Dropped _ | Merged_into _ | Revised_into _ | Superseded_by _ | Retracted _ | Molted _ ->
        None in
    item fact, missing
  in
  let added = List.map item effects.added and removed = List.map loss effects.removed in
  let move : string Stock.movement =
    { at_revision = revision; dated = Keeper_memory_time.displayable at
    ; gains = List.map (fun x -> x.id) added; touches = effects.touched
    ; losses = List.map (fun (x, _) -> x.id) removed }
  in
  {at; move; added; removed}
;;

let fold_premises f acc x =
  List.fold_left (fun acc (rule : Types.derivation) ->
    List.fold_left f acc rule.premise_ids) acc x.rules
;;

let edges change index x =
  fold_premises (fun index key ->
    Keys.update key (fun ids ->
      let ids = change x.id (Option.value ids ~default:Ids.empty) in
      if Ids.is_empty ids then None else Some ids) index)
    index x
;;

let insert s x =
  { s with known = Keys.add x.id (x, Seen.Exact x.seen) s.known
         ; dependents = edges Ids.add s.dependents x }
;;

let snapshot facts =
  List.fold_left (fun s fact ->
    if Types.is_ordinary fact then
      let x = item fact in
      insert {s with ids = Ids.add x.id s.ids; size = s.size + 1} x
    else s) empty facts
;;

let rec remove s = function
  | [] -> Some s
  | x :: rest ->
    match Keys.find_opt x.id s.known with
    | Some (stored, limit)
      when String.equal stored.digest x.digest && Seen.accepts le (Some limit) x.seen ->
      let known = Keys.remove x.id s.known in
      let dependents = edges Ids.remove s.dependents stored in
      remove {s with known; dependents} rest
    | Some _ | None -> None
;;

type direction =
  | Forward
  | Backward
  | Witnessed of { stamp : float; previous : item Keys.t }

let same a b = String.equal a.digest b.digest && Float.equal a.seen b.seen

let attach (row : Librarian_formation_row.commit) e =
  if row.revision = e.move.at_revision && Float.equal row.at e.at
     && List.equal same (List.map item row.added) e.added
     && List.equal String.equal (List.map fst row.removed) e.move.losses
  then Some {e with move = {e.move with touches = row.touched}}
  else None
;;

(* The snapshot delta retains the complete old version of every changed
   fact. A remove/add pair with byte-identical input and output is absent
   from the delta, as is a reobservation that kept the same timestamp. *)
let witnessed (image : Keeper_memory_os_current_types.t) e =
  let index map (f : Types.fact) =
    if Types.is_ordinary f then
      let x = item f in Keys.add x.id x map
    else map
  in
  let previous = List.fold_left index Keys.empty image.change.removed in
  let incoming = List.fold_left (fun map x -> Keys.add x.id x map) Keys.empty e.added in
  let agrees (x, _) =
    match Keys.find_opt x.id previous with
    | Some prior -> same prior x
    | None -> Option.exists (same x) (Keys.find_opt x.id incoming)
  in
  let records = List.filter_map (fun (x, missing) ->
    Option.map (fun ids -> x, ids) missing) e.removed in
  let recorded (r : Keeper_memory_os_current_types.support_invalidation) =
    item r.fact, r.missing_premise_ids in
  let agrees_on_loss (x, ids) (y, expected) =
    same x y && List.equal String.equal ids expected in
  if image.revision = e.move.at_revision && Librarian_snapshot_change.agrees image e.move
     && List.for_all agrees e.removed
     && List.equal agrees_on_loss records (List.map recorded image.change.invalidated)
  then Some (Witnessed {stamp = image.updated_at; previous}) else None
;;

let touch direction at known id =
  let* map = known in
  match direction, Keys.find_opt id map with
  | Forward, None -> Some map (* An unconstrained ID in a hypothetical opening. *)
  | (Witnessed _ | Backward), None -> None
  | Witnessed {stamp; previous}, Some (x, _) ->
    let recorded = Keys.find_opt id previous in
    let* limit = Memory_support_laws.Witness.restore le Float.equal stamp x.seen
        (Option.map (fun old -> old.seen) recorded) in
    Some (Keys.add id (Option.value ~default:x recorded, limit) map)
  | Backward, Some (x, limit) ->
    let* earlier = Seen.rewind le at limit in
    Some (Keys.add id (x, earlier) map)
  | Forward, Some (x, Seen.Exact prior) ->
    Some (Keys.add id (x, Seen.Exact (Seen.touch le prior at)) map)
  | Forward, Some (_, Seen.At_most _) -> None
;;

(* Visit only changes and their transitive dependents. A surviving cycle
   may have just lost its sole path from an observation. *)
let affected s changed =
  let pending = Queue.create () in
  let visited = ref Ids.empty in
  let visit id =
    if not (Ids.mem id !visited) then (
      visited := Ids.add id !visited;
      Queue.add id pending)
  in
  List.iter visit changed;
  while not (Queue.is_empty pending) do
    let id = Queue.take pending in
    Option.iter (Ids.iter visit) (Keys.find_opt id s.dependents)
  done;
  Ids.fold (fun id acc ->
    match Keys.find_opt id s.known with
    | Some (({rules = _ :: _; _} as x), _) -> Keys.add id x acc
    | Some ({rules = []; _}, _) | None -> acc) !visited Keys.empty
;;

(* The queue proposes an order. The checker reads the original rules
   afresh. Never use any of the targets as initial observations. *)
let supported s targets =
  if Keys.is_empty targets then true else
  let external_root = Frontier.external_root
      (fun id -> Ids.mem id s.ids) (fun id -> Keys.mem id targets) in
  let seed acc k = if external_root k then Ids.add k acc else acc in
  let seeds = Keys.fold (fun _ x acc -> fold_premises seed acc x) targets Ids.empty in
  let rules = Keys.fold (fun id x acc ->
    List.fold_left (fun acc (d : Types.derivation) -> (id, d.premise_ids) :: acc) acc x.rules)
      targets [] in
  let order = ref [] in
  let on_derived id = order := id :: !order in
  let (_ : Ids.t) = Keeper_memory_support_queue.close ~seeds ~rules ~on_derived in
  let alternatives key = match Keys.find_opt key targets with
    | None -> []
    | Some x -> List.map (fun (d : Types.derivation) -> d.premise_ids) x.rules
  in
  let keys = Keys.fold (fun id _ acc -> id :: acc) targets [] in
  Memory_support_laws.certify Ids.mem Ids.add alternatives seeds keys (List.rev !order)
;;

let reports before after removed =
  List.for_all (function
    | _, None -> true
    | x, Some reported ->
      let alternatives = List.map (fun (r : Types.derivation) -> r.premise_ids) x.rules in
      let expected = Support.missing_premises_for after x.rules in
      Memory_balance_laws.Support.justified (List.equal String.equal)
        (fun key -> Ids.mem key before) (fun key -> Ids.mem key after)
        x.id alternatives expected reported)
    removed
;;

let apply direction s e =
  let removed = List.map fst e.removed in
  let move, out, into = match direction with
    | Forward -> e.move, removed, e.added
    | Backward | Witnessed _ -> Stock.reverse e.move, e.added, removed
  in
  let* ids, size = Stock.update Ids.mem Ids.remove Ids.add Int.max_int (s.ids, s.size) move in
  let* kept = remove s out in
  let* known = List.fold_left (touch direction e.at) (Some kept.known) move.touches in
  let next = List.fold_left insert {kept with known; ids; size} into in
  let before, after = match direction with Forward -> s, next | Backward | Witnessed _ -> next, s in
  let changed = List.fold_left (fun keys x ->
    match x.rules with [] -> keys | _ :: _ -> x.id :: keys) move.losses into in
  if reports before.ids after.ids e.removed && supported next (affected next changed)
  then Some next else None
;;

let advance = apply Forward
let undo ?image stock e =
  let* direction = match image with
    | None -> Some Backward
    | Some snapshot -> witnessed snapshot e
  in
  apply direction stock e
;;

(* For an unknown opening, a withdrawal before any local gain also
   describes the earlier fact. A later touch may only raise its time,
   so the reported time itself is a possible initial value. Alternatives
   on added or explicitly removed facts give optional roots, subject to
   every recorded membership constraint in the segment. *)
let candidate rows =
  let optional = ref Ids.empty in
  let potential x = optional := fold_premises (fun ids k -> Ids.add k ids) !optional x in
  let observe e : string Opening.evidence =
    List.iter potential e.added;
    let collect (premises, absent) (x, missing) =
      match missing with
      | None -> potential x; premises, absent
      | Some missing ->
        fold_premises (fun ids k -> k :: ids) premises x, List.rev_append missing absent
    in
    let reported_premises, missing = List.fold_left collect ([], []) e.removed in
    { withdrawn = e.move.losses; touched = e.move.touches; gained = e.move.gains
    ; reported_premises; missing }
  in
  let newest_first = List.rev_map observe rows in
  let ids = Opening.candidate Ids.add Ids.remove !optional newest_first in
  let restore map e =
    let kept = List.fold_left (fun acc x -> Keys.remove x.id acc) map e.added in
    List.fold_left (fun acc (x, _) -> Keys.add x.id x acc) kept e.removed
  in
  let prior = List.fold_left restore Keys.empty (List.rev rows) in
  let s = Keys.fold (fun _ x s -> insert s x) prior {empty with ids; size = Ids.cardinal ids} in
  if Keys.for_all (fun id _ -> Ids.mem id ids) prior &&
     supported s (Keys.filter (fun _ x -> not (List.is_empty x.rules)) prior)
  then Some s else None
;;

let possible ~starts_empty rows =
  let rec replay s = function
    | [] -> true
    | e :: rest ->
      match advance s e with None -> false | Some next -> replay next rest
  in
  match (if starts_empty then Some empty else candidate rows) with
  | None -> false
  | Some opening -> replay opening rows
;;

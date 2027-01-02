module Ref = Ids.Turn_ref
module Origin = Causal_origin
module Passage = Patchbay_passage

open Result.Syntax

type gap = Missing | Unreadable

type event =
  | Turn of { turn_ref : Ref.t; at : float; request_latency_ms : int option }
  | Passage of { patch_id : string; cable_id : string; at : float }
  | Verification of { verification_id : string; at : float }
  | Gap of { turn_ref : Ref.t; reason : gap }

type relation =
  | Delegated
  | Returned
  | Delivered
  | Woken
  | Submitted
  | Followed_up

type node = { id : string; depth : int; keeper : string; event : event }
type edge = { parent_id : string; child_id : string; relation : relation }
type t = { root_id : string; nodes : node list; edges : edge list; truncated : bool }
type error = Discovery_unavailable

(* A failed inventory or stream cannot establish the connected component.
   Its error may name private Keepers, files or counts. *)
let discovery result = Result.map_error (fun _ -> Discovery_unavailable) result

(* References are local to a Keeper. A single event can go to several
   Keepers, or to one Keeper through several cables. *)
type invocation = { name : string; reference : Ref.t }

type delivery =
  { sender : invocation
  ; receiver : string
  ; event_id : string
  ; patch_id : string
  ; cable_id : string
  ; delivered_at : float
  }

type request =
  { worker : string
  ; verification_id : string
  ; task_id : string
  ; producer : Ref.t option
  ; submitted_at : float
  }

type key =
  | Invocation of invocation
  | Delivery of delivery
  | Submission of request

let at = function
  | Turn { at; _ } | Passage { at; _ } | Verification { at; _ } -> Some at
  | Gap _ -> None
;;

let exact config { name; reference } =
  let store = Keeper_types_support.keeper_turn_record_store config name in
  match Server_keeper_turn_records.read_exact ~store ~keeper:name ~turn_ref:reference with
  | Ok (Some row, _) when Float.is_finite row.ts ->
    let request_latency_ms =
      match row.request_latency_ms with
      | Some ms when ms >= 0 && ms <= 2147483647 -> Some ms
      | None | Some _ -> None
    in
    Turn { turn_ref = reference; at = row.ts; request_latency_ms }, row.causal_origin
  | Ok (None, _) -> Gap { turn_ref = reference; reason = Missing }, None
  | Ok (Some _, _) | Error _ -> Gap { turn_ref = reference; reason = Unreadable }, None
;;

(* A switched cable can have an intermediate module at either end. If an
   address names a Keeper, it must agree with the resolved endpoint. *)
let keeper_at = function
  | Patchbay_first_class.Mod_keeper name -> Some name
  | Mod_group _ | Mod_goal _ | Mod_tasks | Mod_verifier | Mod_panel _
  | Mod_board _ | Mod_schedule _ | Mod_addon _ | Mod_tool _ | Mod_utility _
  | Mod_walk _ -> None
;;

let matches equal value = Option.fold ~none:true ~some:(equal value)

let delivery ~readable (line : Passage.t) =
  let open Option.Syntax in
  let* receiver, event_id = Passage.delivered_row line in
  let* reference = line.origin_turn_ref in
  let source = keeper_at line.envelope.source in
  let* name = match source with Some _ -> source | None -> line.envelope.actor in
  if readable name && readable receiver && Float.is_finite line.at
     && matches String.equal name line.envelope.actor
     && matches String.equal name (keeper_at line.ends.from_end.owner)
     && matches String.equal receiver (keeper_at line.ends.to_end.target)
  then Some { sender = { name; reference }; receiver; event_id; patch_id = line.patch_id;
              cable_id = line.cable_id; delivered_at = line.at }
  else None
;;

(* Project away the submitted output before joining. In particular an
   unreadable file of unknown ownership is never a gap or a counter.
   Keep one bounded, workspace-scoped caller-independent listing per
   workspace so [Verification.list_projected] reuses
   [File_version_cache.Strict] (with deleted-path pruning and a finite cap)
   and [Single_flight], without sharing state across workspaces or leaking
   removed requests. Per-request Keeper authorization is enforced strictly on
   read against [scan.readable], and [scan.unreadable] is never exposed. *)
let max_cached_workspaces = 16
let max_cached_requests_per_workspace = 4096

let workspace_listings_mutex = Stdlib.Mutex.create ()

let workspace_listings
  : (string, (request * Origin.t option) option Verification.listing) Hashtbl.t
  =
  Hashtbl.create max_cached_workspaces
;;

let listing_for_workspace base_path =
  let key = Workspace_verification_store.verifications_dir base_path in
  Stdlib.Mutex.protect workspace_listings_mutex (fun () ->
    match Hashtbl.find_opt workspace_listings key with
    | Some listing -> listing
    | None ->
      if Hashtbl.length workspace_listings >= max_cached_workspaces then
        Hashtbl.clear workspace_listings;
      let listing =
        Verification.listing
          ~max_entries:max_cached_requests_per_workspace
          ~project:(fun (req : Verification.verification_request) ->
            if not (Float.is_finite req.created_at) then Ok None
            else
              let* () = Verification.check_shown req in
              let entry =
                { worker = req.worker; verification_id = req.id; task_id = req.task_id;
                  producer = req.origin_turn_ref; submitted_at = req.created_at }
              in
              Ok (Some (entry, req.causal_origin))) ()
      in
      Hashtbl.replace workspace_listings key listing;
      listing)
;;

let requests ~base_path ~readable =
  let listing = listing_for_workspace base_path in
  let* scan = discovery (Verification.list_projected listing base_path) in
  Ok
    (List.filter_map
       (function
        | Some ((entry, _) as pair) when readable entry.worker -> Some pair
        | Some _ | None -> None)
       scan.readable)
;;

(* Reverse references exist only on downstream ledger rows. Retain up to a
   dedicated compact-key budget within this request, decoupled from
   [max_nodes] so a small page does not re-parse every store on each BFS
   layer. If a scan outgrows it, drop the buffer and stream again at the next
   depth instead of cutting off old rows or constructing an unbounded fleet
   graph. *)
let max_replay_keys = 8192

let replay ~limit scan =
  let saved = ref None in
  fun visit ->
    match !saved with
    | Some rows ->
      let meter = Eio_guard.create_yield_meter () in
      Ok
        (List.iter
           (fun row ->
             Eio_guard.yield_step meter;
             visit row)
           rows)
    | None ->
      let left = ref limit and rows = ref [] in
      let* () =
        scan (fun row ->
          if !left > 0 then (
            rows := row :: !rows;
            decr left)
          else if !left = 0 then (
            rows := [];
            left := -1);
          visit row)
      in
      if !left >= 0 then saved := Some (List.rev !rows);
      Ok ()
;;

let store_scan_hook : (unit -> unit) option Atomic.t = Atomic.make None

let scan store decode visit =
  Option.iter (fun hook -> hook ()) (Atomic.get store_scan_hook);
  let meter = Eio_guard.create_yield_meter () in
  let take entry =
    Eio_guard.yield_step meter;
    match entry with
    | Dated_jsonl.Malformed_json _ -> ()
    | Parsed json -> Option.iter visit (decode json)
  in
  (* Discovery only. Absence or damage is determined by [exact] at an
     authorized address, never inferred from an unrelated malformed row. *)
  discovery (Dated_jsonl.iter_all_entries_result store take)
;;

let openings config ~readable ~limit =
  let* inventory =
    discovery (Keeper_meta_store.retained_keepers_read_only_result ~reads_keeper:readable config)
  in
  let scan_keeper visit name =
    let decode json =
      let open Option.Syntax in
      let* _ = Json_util.assoc_member_opt "causal_origin" json in
      let* row = Turn_record.of_json json |> Result.to_option in
      let* cause = row.causal_origin in
      match cause with
      | Origin.Direct_message _ | Scheduled _ | Event_wake _ | Autonomous_cadence -> None
      | Delegated_turn _ | Delegate_completion _ | Patchbay_passage _ | Verification_followup _ ->
        if String.equal name row.keeper then Some ({ name; reference = row.turn_ref }, cause)
        else None
    in
    scan (Keeper_types_support.keeper_turn_record_store config name) decode visit
  in
  let rec scan_all visit = function
    | [] -> Ok ()
    | name :: rest ->
      let* () = scan_keeper visit name in
      scan_all visit rest
  in
  Ok (replay ~limit (fun visit -> scan_all visit inventory.names))
;;

let deliveries config ~readable ~limit =
  let store =
    Dated_jsonl.open_store
      (Dated_jsonl.Store.at (Workspace.dated_store_root config)
         Dated_jsonl.Store.Root.Patchbay_passages)
  in
  let decode json =
    Option.bind (Result.to_option (Passage.of_yojson json)) (delivery ~readable)
  in
  replay ~limit (scan store decode)
;;

(* A named, readable parent remains an address even if retention has
   removed its row. An event id alone cannot establish such an address. *)
let explicit_parent (vertex : key * Origin.t option) =
  match vertex with
  | Invocation _, Some (Origin.Delegated_turn { parent_keeper; origin_turn_ref; _ }) ->
    Option.map (fun reference -> { name = parent_keeper; reference }, Delegated) origin_turn_ref
  | Invocation _, (None | Some (Origin.Direct_message _ | Patchbay_passage _ | Scheduled _
                           | Verification_followup _ | Delegate_completion _
                           | Event_wake _ | Autonomous_cadence)) -> None
  | Delivery d, _ -> Some (d.sender, Delivered)
  | Submission r, _ ->
    Option.map (fun reference -> { name = r.worker; reference }, Submitted) r.producer
;;

(* The optional hints on a wake narrow the join. They never replace the
   receiver and event identity, or the Task and verification identity. *)
let wake ((parent, opening) : key * Origin.t option) child (cause : Origin.t) =
  match cause with
  | Origin.Delegate_completion { child_keeper; operation_id } ->
    (match parent, opening with
     | Invocation p, Some (Origin.Delegated_turn { parent_keeper; operation_id = Some id; _ }) ->
       if String.equal child_keeper p.name && String.equal child.name parent_keeper
          && String.equal operation_id id then Some Returned else None
     | Invocation _, (None | Some (Delegated_turn { operation_id = None; _ }
                         | Direct_message _ | Patchbay_passage _ | Scheduled _
                         | Verification_followup _ | Delegate_completion _
                         | Event_wake _ | Autonomous_cadence))
     | (Delivery _ | Submission _), _ -> None)
  | Patchbay_passage { event_id; patch_id; cable_id; origin_turn_ref } ->
    (match parent with
     | Delivery d ->
       if String.equal d.receiver child.name && String.equal d.event_id event_id
          && matches String.equal d.patch_id patch_id && matches String.equal d.cable_id cable_id
          && matches Ref.equal d.sender.reference origin_turn_ref
       then Some Woken else None
     | Invocation _ | Submission _ -> None)
  | Verification_followup { task_id; verification_id; origin_turn_ref } ->
    (match parent with
     | Submission r ->
       if String.equal child.name r.worker && String.equal r.task_id task_id
          && String.equal r.verification_id verification_id
          && Option.fold ~none:true ~some:(fun actual -> matches Ref.equal actual origin_turn_ref) r.producer
       then Some Followed_up else None
     | Invocation _ | Delivery _ -> None)
  | Delegated_turn _ | Direct_message _ | Scheduled _ | Event_wake _ | Autonomous_cadence -> None
;;

let relation parent ((key, opening) as child) =
  match explicit_parent child with
  | Some (p, kind) -> if fst parent = Invocation p then Some kind else None
  | None ->
    (match key with
     | Invocation turn -> Option.bind opening (wake parent turn)
     | Delivery _ | Submission _ -> None)
;;

(* Breadth first in both directions, preserving the orientation of every
   edge. Only admitted keys have IDs. Seeing a cycle at the exact limit
   neither spends another node nor makes the answer look truncated. *)
let walk ~max_nodes ~max_depth ~describe ~expand root =
  let ids = Hashtbl.create max_nodes and edges = Hashtbl.create max_nodes in
  let nodes = ref [] and truncated = ref false in
  let add key =
    let id = string_of_int (Hashtbl.length ids) in
    Hashtbl.add ids key id;
    id
  in
  let root_id = add root in
  let rec layer depth keys =
    Eio_guard.check_if_ready ();
    let next = ref [] in
    let include_key key =
      if not (Hashtbl.mem ids key) then (
        if depth < max_depth && Hashtbl.length ids < max_nodes then (
          ignore (add key);
          next := key :: !next)
        else truncated := true)
    in
    let connect parent child relation =
      include_key parent;
      include_key child;
      match Hashtbl.find_opt ids parent, Hashtbl.find_opt ids child with
      | Some parent_id, Some child_id -> Hashtbl.replace edges { parent_id; child_id; relation } ()
      | None, _ | Some _, None -> ()
    in
    let current = List.map (fun key ->
      let keeper, event, origin = describe key in
      nodes := { id = Hashtbl.find ids key; depth; keeper; event } :: !nodes;
      key, origin) keys
    in
    let* () = expand current connect in
    match !next with
    | [] -> Ok ()
    | _ :: _ as keys -> layer (depth + 1) (List.rev keys)
  in
  let* () = layer 0 [root] in
  let by_time a b = Option.compare Float.compare (at a.event) (at b.event) in
  Ok { root_id
     ; nodes = List.stable_sort by_time (List.rev !nodes)
     ; edges = Hashtbl.to_seq_keys edges |> List.of_seq |> List.sort Stdlib.compare
     ; truncated = !truncated
     }
;;

let read ~config ~readable ~keeper ~turn_ref ~max_depth ~max_nodes =
  Eio_guard.check_if_ready ();
  let max_depth = Int.min 16 (Int.max 0 (Option.value max_depth ~default:6)) in
  let max_nodes = Int.min 256 (Int.max 1 (Option.value max_nodes ~default:64)) in
  let* openings = openings config ~readable ~limit:max_replay_keys in
  let deliveries = deliveries config ~readable ~limit:max_replay_keys in
  let* requests = requests ~readable ~base_path:config.Workspace.base_path in
  let records = Hashtbl.create max_nodes in
  let record turn =
    match Hashtbl.find_opt records turn with
    | Some answer -> answer
    | None ->
      let answer = exact config turn in
      if Hashtbl.length records < max_nodes then Hashtbl.add records turn answer;
      answer
  in
  let producer (r, cause) =
    let open Option.Syntax in
    let* reference = r.producer in
    let* origin = cause in
    Some ({ name = r.worker; reference }, origin)
  in
  let describe = function
    | Invocation turn ->
      let event, opening = record turn in
      let cause =
        match event with
        | Gap _ ->
          List.find_map (fun request ->
            match producer request with
            | Some (target, origin) when target = turn -> Some origin
            | Some _ | None -> None) requests
        | Turn _ | Passage _ | Verification _ -> opening
      in
      turn.name, event, cause
    | Delivery d ->
      d.receiver, Passage { patch_id = d.patch_id; cable_id = d.cable_id; at = d.delivered_at }, None
    | Submission r ->
      r.worker, Verification { verification_id = r.verification_id; at = r.submitted_at }, None
  in
  let expand current connect =
    List.iter (fun ((key, _) as vertex) ->
      Option.iter (fun (parent, kind) ->
        if readable parent.name then connect (Invocation parent) key kind)
        (explicit_parent vertex)) current;
    let consider ?(confirm = fun () -> true) ((key, _) as candidate) =
      List.iter (fun ((other, _) as vertex) ->
        let link parent child kind = if confirm () then connect parent child kind in
        Option.iter (link other key) (relation vertex candidate);
        Option.iter (link key other) (relation candidate vertex)) current
    in
    let* () = openings (fun (turn, cause) -> consider (Invocation turn, Some cause)) in
    let has_turn =
      List.exists (function Invocation _, _ -> true | (Delivery _ | Submission _), _ -> false)
        current
    in
    let* () =
      if has_turn then deliveries (fun d -> consider (Delivery d, None)) else Ok ()
    in
    let meter = Eio_guard.create_yield_meter () in
    List.iter (fun ((r, _) as request) ->
      Eio_guard.yield_step meter;
      if has_turn then consider (Submission r, None);
      (* Verification retains the producer's opening too. It may bridge a
         missing turn, but cannot override a readable turn's own record. *)
      Option.iter (fun (turn, cause) ->
        let confirm () =
          match fst (record turn) with
          | Gap _ -> true
          | Turn _ | Passage _ | Verification _ -> false
        in
        consider ~confirm (Invocation turn, Some cause)) (producer request))
      requests;
    Ok ()
  in
  walk ~max_depth ~max_nodes ~describe ~expand
    (Invocation { name = keeper; reference = turn_ref })
;;

module For_testing = struct
  let max_replay_keys = max_replay_keys

  let with_store_scan_hook hook f =
    let previous = Atomic.exchange store_scan_hook (Some hook) in
    Eio_guard.protect ~finally:(fun () -> Atomic.set store_scan_hook previous) f
  ;;

  let workspace_request_cache_size ~base_path =
    let key = Workspace_verification_store.verifications_dir base_path in
    let listing =
      Stdlib.Mutex.protect workspace_listings_mutex (fun () ->
        Hashtbl.find_opt workspace_listings key)
    in
    match listing with
    | None -> 0
    | Some listing -> Verification.For_testing.cached_entry_count listing
  ;;
end

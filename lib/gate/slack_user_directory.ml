(* Slack_user_directory — inbound identity rendering for Slack user ids
   (issue #28376).

   Maps [U…]/[W…] ids to display labels via an injected [users.info] fetch,
   with a TTL cache so one lookup serves a conversation instead of one call
   per message. Failures are cached too, on a shorter TTL: a permanently
   failing id (e.g. the bot token lacks the [users:read] scope) would
   otherwise refetch on every inbound message without changing the outcome,
   while the shorter TTL still picks a scope fix up promptly. The raw id is
   never replaced as an identity key anywhere — this module only renders.

   The fetch and the clock are injected so cache behavior is deterministic
   under test. Cache sections are short [Stdlib.Mutex] holds (cross-domain
   safe, mirroring [Subsystem_health]); the fetch itself runs outside the
   lock, so two concurrent misses may fetch twice — idempotent and rarer
   than a lock held across HTTP. *)

type entry =
  | Known of Slack_rest_client.user_info_ok
  | Fetch_failed

type cache_capacity =
  | Unbounded
  | Max_entries of int

type config =
  { success_ttl_sec : float
  ; failure_ttl_sec : float
  ; capacity : cache_capacity
  }

type cache_slot =
  { entry : entry
  ; fetched_at : float
  ; mutable last_used_seq : int
  }

type profile_result = (Slack_rest_client.user_info_ok, Slack_rest_client.error) result

type t =
  { fetch : user_id:string -> profile_result
  ; on_display_miss : (unit -> profile_result) -> profile_result option
  ; now : unit -> float
  ; config : config
  ; mu : Mutex.t
  ; cache : (string, cache_slot) Hashtbl.t
  ; mutable next_seq : int
  }

let validate_config config =
  (match config.capacity with
   | Unbounded -> ()
   | Max_entries n when n > 0 -> ()
   | Max_entries _ ->
     invalid_arg "Slack_user_directory.create: Max_entries must be positive");
  config

let create_with_config ~config ?(on_display_miss = fun read -> Some (read ())) ~fetch ~now () =
  let config = validate_config config in
  { fetch
  ; on_display_miss
  ; now
  ; config
  ; mu = Mutex.create ()
  ; cache = Hashtbl.create 32
  ; next_seq = 0
  }

let create ~success_ttl_sec ~failure_ttl_sec ?(capacity = Unbounded) ?on_display_miss ~fetch ~now () =
  create_with_config
    ~config:{ success_ttl_sec; failure_ttl_sec; capacity }
    ?on_display_miss ~fetch ~now ()

let config t = t.config

let with_mu t f = Mutex.protect t.mu f

(* Slack's documented display precedence: the user-chosen display name, then
   the profile real name, then the legacy handle. A profile with no usable
   name resolves to [None] (rendered as the raw id by callers). *)
let label_of_user_info (info : Slack_rest_client.user_info_ok) =
  match info.display_name, info.real_name, info.name with
  | Some label, _, _ | None, Some label, _ | None, None, Some label ->
    Some label
  | None, None, None -> None

(* A profile without a usable name is asked again as soon as a failure. *)
let entry_ttl t = function
  | Known info when Option.is_some (label_of_user_info info) -> t.config.success_ttl_sec
  | Known _ | Fetch_failed -> t.config.failure_ttl_sec

let live_entry t ~user_id =
  let found = with_mu t (fun () -> Hashtbl.find_opt t.cache user_id) in
  match found with
  | None -> None
  | Some slot ->
    let now = t.now () in
    if now -. slot.fetched_at < entry_ttl t slot.entry
    then (
      with_mu t (fun () ->
        match Hashtbl.find_opt t.cache user_id with
        | Some current when Float.equal current.fetched_at slot.fetched_at ->
          t.next_seq <- t.next_seq + 1;
          current.last_used_seq <- t.next_seq
        | Some _ | None -> ());
      Some slot.entry)
    else (
      with_mu t (fun () ->
        match Hashtbl.find_opt t.cache user_id with
        | Some current when Float.equal current.fetched_at slot.fetched_at ->
          Hashtbl.remove t.cache user_id
        | Some _ | None -> ());
      None)

let prune_expired_locked t ~now =
  let expired_keys =
    Hashtbl.fold
      (fun user_id slot acc ->
         if now -. slot.fetched_at < entry_ttl t slot.entry
         then acc
         else user_id :: acc)
      t.cache
      []
  in
  List.iter (Hashtbl.remove t.cache) expired_keys

let evict_lru_one_locked t =
  let victim =
    Hashtbl.fold
      (fun key slot best ->
         match best with
         | None -> Some (key, slot.last_used_seq)
         | Some (best_key, best_seq) ->
           if slot.last_used_seq < best_seq
              || (slot.last_used_seq = best_seq && String.compare key best_key < 0)
           then Some (key, slot.last_used_seq)
           else best)
      t.cache
      None
  in
  match victim with
  | Some (key, _) -> Hashtbl.remove t.cache key
  | None -> ()

let store_entry t ~user_id entry =
  let now = t.now () in
  with_mu t (fun () ->
    prune_expired_locked t ~now;
    (match t.config.capacity with
     | Unbounded -> ()
     | Max_entries max_entries ->
       if not (Hashtbl.mem t.cache user_id)
       then
         while Hashtbl.length t.cache >= max_entries do
           evict_lru_one_locked t
         done);
    t.next_seq <- t.next_seq + 1;
    Hashtbl.replace t.cache user_id
      { entry; fetched_at = now; last_used_seq = t.next_seq })

(* The gateway and a thread read each keep the profile they used to
   identify the writer. A reply for a different account cannot fill
   either cache, even if that account belongs to the same workspace. *)
type lookup_error = Different_user | Lookup_failed of Slack_rest_client.error

let checked_profile ~user_id = function
  | Error error -> Error (Lookup_failed error)
  | Ok (info : Slack_rest_client.user_info_ok) ->
    if String.equal info.user_id user_id then Ok info else Error Different_user
;;

let store_response t ~user_id response =
  let fetched = checked_profile ~user_id response in
  store_entry t ~user_id
    (match fetched with Ok info -> Known info | Error _ -> Fetch_failed);
  fetched

(* A remembered failure is asked again: the caller has nothing to show
   instead, and its event is sent again a few times at most. *)
let user_info t ~user_id =
  match live_entry t ~user_id with
  | Some (Known info) -> Ok info
  | Some Fetch_failed | None -> store_response t ~user_id (t.fetch ~user_id)

let user_info_for_display t ~user_id =
  (* Slack omits [user] on bot and system events, so an empty id reaches here.
     It can never resolve -- users.info answers user_not_found -- and letting it
     through spends an API call, a WARN naming no one, and a failure-cache entry
     keyed on "" to learn that. Answer it here instead (#28402). *)
  if String.equal user_id ""
  then None
  else
    match live_entry t ~user_id with
    | Some (Known info) -> Some (Ok info)
    | Some Fetch_failed -> None
    | None ->
      (* A message's deadline says nothing about this user. Only an
         actual response may fill the failure cache. *)
      match t.on_display_miss (fun () -> t.fetch ~user_id) with
      | None -> None
      | Some response ->
        match store_response t ~user_id response with
        | Ok info -> Some (Ok info)
        | Error Different_user -> None
        | Error (Lookup_failed error) -> Some (Error error)

type display = { workspace : string option; label : string option }

let display_of_profile ~team_id ~user_id (profile : Slack_rest_client.user_info_ok option) =
  match profile with
  | Some info
    when String.equal user_id info.user_id
         && (Option.is_none team_id || Option.equal String.equal team_id info.team_id) ->
    { workspace = info.team_id; label = label_of_user_info info }
  | Some _ | None -> { workspace = team_id; label = None }
;;

let display_profile t ~user_id =
  match user_info_for_display t ~user_id with
  | None -> None
  | Some (Ok info) -> Some info
  | Some (Error error) ->
    Log.Server.warn
      "slack users.info failed for %s (raw id will render until retry \
       in %.0fs): %s"
      user_id t.config.failure_ttl_sec
      (Format.asprintf "%a" Slack_rest_client.pp_error error);
    None

let display_label ?team_id t ~user_id =
  (display_of_profile ~team_id ~user_id (display_profile t ~user_id)).label
;;

type self = Connector_self_mention.t =
  | Bot_user_id_unknown
  | Bound_keeper of { bot_user_id : string; keeper_name : string }

let mention_name ~self ~known_keeper_of_bot ~remembered directory ~user_id ~label =
  let keeper_label =
    match Connector_self_mention.label self ~user_id with
    | Some _ as keeper_name -> keeper_name
    | None -> known_keeper_of_bot user_id
  in
  match keeper_label, label with
  | (Some _ as keeper_name), (Some _ | None) -> keeper_name
  | None, (Some _ as written) ->
    (* <@U…|label>: Slack already supplied the label; no fetch needed. *)
    written
  | None, None ->
    let profile = Option.bind directory (fun t -> display_profile t ~user_id) in
    let display = display_of_profile ~team_id:None ~user_id profile in
    remembered ~team_id:display.workspace ~user_id display.label

(* Slack wire text as a person reads it, before a message reaches keeper
   prompts and durable transcripts ({!Slack_wire_text.render}). This module
   adds only the user names. An unresolvable mention keeps its exact wire
   form: lossless, never a guessed name. *)
let render_text directory ~self ?(known_keeper_of_bot = fun _ -> None)
    ?(remembered = fun ~team_id:_ ~user_id:_ looked_up -> looked_up)
    ?(usergroup = fun ~usergroup_id:_ -> None) ~channel text =
  Slack_wire_text.render text ~channel ~usergroup
    ~user:(mention_name ~self ~known_keeper_of_bot ~remembered directory)

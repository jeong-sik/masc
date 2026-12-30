(* Cache the checked profile, never a sender permission. Display lookups
   also remember failures briefly. A mandatory lookup can retry at once.
   An app's outstanding reads and their cache writes outlive a single ACK
   deadline. No cache lock is held during a Web API request. *)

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
type lookup_error = Different_user | Lookup_failed of Slack_rest_client.error
type lookup_result = (Slack_rest_client.user_info_ok, lookup_error) result

type t =
  { fetch : user_id:string -> profile_result
  ; requests : lookup_result Slack_directory_read.t option
  ; on_display_miss : (unit -> lookup_result) -> lookup_result option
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

let create_with_config ~config ?sw ?(on_display_miss = fun read -> Some (read ())) ~fetch ~now () =
  let config = validate_config config in
  { fetch
  ; requests = Option.map (fun sw -> Slack_directory_read.create ~sw) sw
  ; on_display_miss
  ; now
  ; config
  ; mu = Mutex.create ()
  ; cache = Hashtbl.create 32
  ; next_seq = 0
  }

let create ~success_ttl_sec ~failure_ttl_sec ?(capacity = Unbounded) ?sw ?on_display_miss ~fetch ~now () =
  create_with_config
    ~config:{ success_ttl_sec; failure_ttl_sec; capacity }
    ?sw ?on_display_miss ~fetch ~now ()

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
  let now = t.now () in
  with_mu t (fun () ->
    match Hashtbl.find_opt t.cache user_id with
    | None -> None
    | Some slot when now -. slot.fetched_at < entry_ttl t slot.entry ->
      t.next_seq <- t.next_seq + 1;
      slot.last_used_seq <- t.next_seq;
      Some slot.entry
    | Some _ ->
      Hashtbl.remove t.cache user_id;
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

let load_profile t ~user_id =
  let fetch () = store_response t ~user_id (t.fetch ~user_id) in
  match t.requests with
  | None -> fetch ()
  | Some requests ->
    Slack_directory_read.read requests ~key:user_id @@ fun () ->
    (* A previous read can finish between a cache miss and this fiber
       starting. Only a matching profile can satisfy an identity check. *)
    match live_entry t ~user_id with
    | Some (Known info) -> Ok info
    | Some Fetch_failed | None -> fetch ()

let user_info t ~user_id =
  match live_entry t ~user_id with
  | Some (Known info) -> Ok info
  | Some Fetch_failed | None -> load_profile t ~user_id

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
      match t.on_display_miss (fun () -> load_profile t ~user_id) with
      | None | Some (Error Different_user) -> None
      | Some (Ok info) -> Some (Ok info)
      | Some (Error (Lookup_failed error)) -> Some (Error error)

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
    Log.Server.warn "Slack display name unavailable method=users.info reason=%s"
      (Slack_app.error_kind error);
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

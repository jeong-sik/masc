module Loop = Workspace_task_loop_event
module Tag = Masc_domain.Task_status_tag
module Actor = Workspace_task_classify

type kind = Claimed | Started | Submitted | Rejected | Completed | Released | Cancelled

let kind_to_string = function
  | Claimed -> "task_claimed"
  | Started -> "task_started"
  | Submitted -> "task_submitted_for_verification"
  | Rejected -> "task_rejected"
  | Completed -> "task_completed"
  | Released -> "task_released"
  | Cancelled -> "task_cancelled"
;;

type event =
  { at : float
  ; stamp : string
  ; kind : kind
  ; detail : Yojson.Safe.t
  }

type t =
  { events : event list
  ; observation : Yojson.Safe.t
  ; more : bool
  ; incomplete : bool
  }

type change =
  { task_id : string
  ; event : event
  ; after : Tag.t
  ; verification : string option
  }

type row = Other | Unreadable | Unsupported of float | Change of change

let nonempty value = not (String.equal (String.trim value) "")

let ambiguous = function
  | `Assoc fields ->
    let rec duplicate = function
      | [] -> false
      | (key, _) :: rest -> List.mem_assoc key rest || duplicate rest
    in
    duplicate fields
  | _ -> false
;;

(* The separate claim writers have no status fields. An auto-start emits
   its own transition. Never manufacture it from the claim. *)
let of_json ~matches json =
  let open Option.Syntax in
  let get key =
    match Safe_ops.json_string_opt key json with
    | Some value when nonempty value -> Some value
    | Some _ | None -> None
  in
  let actor_is kind = get "actor_kind" = Some (Actor.task_actor_kind_to_string kind) in
  let from_status tag = get Loop.Key.from_status = Some (Tag.to_string tag) in
  let to_status tag = get Loop.Key.to_status = Some (Tag.to_string tag) in
  let make ~task_id ~at ~kind ~after ~actor ~actor_kind ~assignee ~applies =
    let* stamp = get Loop.Key.recorded_at in
    let* source = get Loop.Key.event_type in
    let verification = get "verification_id" in
    if not (nonempty task_id && Float.is_finite at)
       || ambiguous json
       || (Option.is_none verification && (kind = Submitted || kind = Rejected || kind = Completed))
    then None
    else if not applies then Some Other
    else
      let carry keys =
        List.filter_map (fun key -> Option.map (fun value -> key, `String value) (get key)) keys
      in
      let detail =
        [ "source", `String "task_ledger"
        ; "record_type", `String source
        ; "task_id", `String task_id
        ; "actor", `String actor
        ; "actor_kind", `String actor_kind
        ; "assignee", Json_encode.string_opt assignee
        ; "to_status", `String (Tag.to_string after)
        ]
        @ carry [ Loop.Key.from_status; Loop.Key.verdict; "verification_id"
                ; "supersedes_verification_id"; "follows_rejected_verification_id" ]
        @ (match kind with
           | Completed -> carry ["notes"]
           | Rejected | Cancelled -> carry ["reason"]
           | Claimed | Started | Submitted | Released -> [])
      in
      let event = { at; stamp; kind; detail = `Assoc detail } in
      Some (Change { task_id; event; after; verification })
  in
  let claim ~next =
    let* actor = get "agent" in
    let* task_id = get Loop.Key.transition_task in
    let* at = Option.bind (get Loop.Key.recorded_at) Masc_domain.parse_iso8601_opt in
    (* The next-available writer records the agent without an actor_kind. *)
    if actor_is Agent || (next && Safe_ops.safe_member "actor_kind" json = `Null)
    then make ~task_id ~at ~kind:Claimed ~after:Tag.Claimed ~actor
           ~actor_kind:(Actor.task_actor_kind_to_string Agent)
           ~assignee:(Some actor) ~applies:(matches actor)
    else None
  in
  let transition task_id at before after =
    let* actor = get "agent" in
    let edge =
      match (before : Tag.t), (after : Tag.t) with
      | Todo, Claimed -> Some (Claimed, Masc_domain.Claim)
      | Claimed, In_progress -> Some (Started, Start)
      | (Claimed | In_progress | Awaiting_verification), Awaiting_verification ->
        Some (Submitted, Submit_for_verification)
      | (Claimed | In_progress), Todo -> Some (Released, Release)
      | (Todo | Claimed | In_progress | Awaiting_verification), Cancelled -> Some (Cancelled, Cancel)
      | (Todo | Claimed | In_progress | Awaiting_verification | Done | Cancelled),
        (Todo | Claimed | In_progress | Awaiting_verification | Done | Cancelled) -> None
    in
    match edge with
    | None ->
      if ambiguous json || not (nonempty task_id && Float.is_finite at)
         || Option.is_none (get "action")
      then None
      else Some (Unsupported at)
    | Some (kind, action) ->
      let* actor_kind = get "actor_kind" in
      let agent = actor_is Agent in
      let assignee = if kind = Claimed then Some actor else get "assignee" in
      if (not agent && not (actor_is Operator || actor_is System))
         || (not agent && kind <> Released && kind <> Cancelled)
         || (before <> Tag.Todo && Option.is_none assignee)
         || get "action" <> Some (Masc_domain.task_action_to_string action)
      then None
      else make ~task_id ~at ~kind ~after ~actor ~actor_kind ~assignee
             ~applies:((agent && matches actor) || Option.exists matches assignee)
  in
  let verdict task_id at decision =
    let* producer = get Event_kind.Task.producer_payload_key in
    let* actor = get "authority_actor" in
    let* actor_kind = get "authority_kind" in
    let* _ = Shared_types.Completion_authority_kind.of_string actor_kind in
    let kind, after =
      match decision with
      | Masc_domain.Completion_verdict_tag.Approved -> Completed, Tag.Done
      | Rejected -> Rejected, Tag.In_progress
    in
    if from_status Awaiting_verification && to_status after
    then make ~task_id ~at ~kind ~after ~actor ~actor_kind ~assignee:(Some producer)
           ~applies:(matches producer)
    else None
  in
  let read =
    match Loop.of_json json with
    | Event (Transition { task_id; at; from_status; to_status }) ->
      transition task_id at from_status to_status
    | Event (Verdict { task_id; at; verdict = decision }) -> verdict task_id at decision
    | Unreadable_loop_row -> None
    | Not_a_loop_row ->
      (match get Loop.Key.event_type with
       | Some name when String.equal name Loop.claim_type -> claim ~next:false
       | Some name when String.equal name Loop.claim_next_type -> claim ~next:true
       | Some _ -> Some Other
       | None -> None)
  in
  Option.value read ~default:Unreadable
;;

module By_time = Map.Make (struct
    type t = float * int
    let compare = Stdlib.compare
  end)

module By_task = Map.Make (String)

type scan =
  { newest : change By_time.t
  ; last : (float * Tag.t * string option) By_task.t
  ; matched : int
  ; damaged : int
  ; unsupported : int
  }

let empty = { newest = By_time.empty; last = By_task.empty; matched = 0; damaged = 0; unsupported = 0 }

let add ~since ~until ~limit ~matches data entry =
  let row =
    match entry with
    | Dated_jsonl.Malformed_json _ -> Unreadable
    | Dated_jsonl.Parsed json -> of_json ~matches json
  in
  match row with
  | Other -> data
  | Unreadable -> { data with damaged = data.damaged + 1 }
  | Unsupported at ->
    if at < since || at > until then data
    else { data with unsupported = data.unsupported + 1 }
  | Change change ->
    let at = change.event.at in
    if at < since || at > until then data
    else
      let matched = data.matched + 1 in
      let newest = By_time.add (at, matched) change data.newest in
      let newest =
        if matched <= limit then newest
        else By_time.remove (fst (By_time.min_binding newest)) newest
      in
      let last =
        By_task.update change.task_id
          (function
            | Some (previous, _, _) as kept when previous > at -> kept
            | Some _ | None -> Some (at, change.after, change.verification))
          data.last
      in
      { data with newest; last; matched }
;;

let scan config ~matches ~since ~until ~limit =
  let store = Dated_jsonl.open_store (Workspace.task_ledger config) in
  let attempt () =
    let data = ref empty in
    match Jsonl_writer.day_key ~ts:since, Jsonl_writer.day_key ~ts:until with
    | exception Unix.Unix_error _ ->
      Error (Dated_jsonl.Invalid_date_range { since = Float.to_string since; until = Float.to_string until })
    | first, last ->
      Dated_jsonl.iter_committed_range_entries_result store ~since:first ~until:last
        (fun entry -> data := add ~since ~until ~limit ~matches !data entry)
      |> Result.map (fun () -> !data)
  in
  match attempt () with
  | Error error when Dated_jsonl.needs_fresh_window error -> attempt ()
  | (Ok _ | Error _) as result -> result
;;

let snapshot config =
  if not (Workspace.is_initialized config) then "not_initialized", None
  else
    match Workspace.read_backlog_observation_with_source_r config with
    | Error _ -> "unreadable", None
    | Ok { observed_backlog; recovered_from } ->
      Workspace.backlog_authority recovered_from,
      Some (List.fold_left
        (fun map (task : Masc_domain.task) -> By_task.add task.id task map)
        By_task.empty observed_backlog.tasks)
;;

let metadata (task : Masc_domain.task) =
  [ "title", `String task.title; "priority", `Int task.priority ]
;;

(* The backlog has no event identity. Report a current state not witnessed
   in this interval separately, including the pending verification id. *)
let snapshot_only ~matches last (task : Masc_domain.task) =
  let open Option.Syntax in
  let* owner = Masc_domain.task_performer_of_status task.task_status in
  let status = Masc_domain.task_status_tag task.task_status in
  let pending =
    match task.task_status with
    | AwaitingVerification { verification_id; _ } -> Some verification_id
    | Todo | Claimed _ | InProgress _ | Done _ | Cancelled _ -> None
  in
  let witnessed =
    match By_task.find_opt task.id last with
    | None -> false
    | Some (_, after, verification) ->
      Tag.equal status after && (Option.is_none pending || pending = verification)
  in
  if witnessed || not (matches owner) then None
  else Some (task, status, pending)
;;

let snapshot_json ((task : Masc_domain.task), status, pending) =
  `Assoc
    ([ "task_id", `String task.id; "status", `String (Tag.to_string status)
     ; "verification_id", Json_encode.string_opt pending ] @ metadata task)
;;

let read config ~matches ~since ~until ~limit =
  let scan_result = scan config ~matches ~since ~until ~limit in
  let data, status, incomplete =
    match scan_result with
    | Error _ -> empty, "unreadable", true
    | Ok data when data.damaged > 0 || data.unsupported > 0 -> data, "partial", true
    | Ok data -> data, "observed", false
  in
  let authority, backlog = snapshot config in
  let tasks = Option.value backlog ~default:By_task.empty in
  let snapshots =
    By_task.bindings tasks
    |> List.filter_map (fun (_, task) -> snapshot_only ~matches data.last task)
  in
  let events =
    By_time.bindings data.newest
    |> List.map (fun (_, { task_id; event; _ }) ->
      match By_task.find_opt task_id tasks, event.detail with
      | Some task, `Assoc fields ->
        { event with detail = `Assoc (("metadata_source", `String authority) :: metadata task @ fields) }
      | Some _, _ | None, _ -> event)
  in
  let current, terminal =
    List.partition
      (fun ((task : Masc_domain.task), _, _) -> not (Masc_domain.task_status_is_terminal task.task_status))
      snapshots
  in
  let count = List.length snapshots in
  let shown = List.take limit current in
  let shown = shown @ List.take (limit - List.length shown) terminal in
  let snapshot_read = Option.is_some backlog in
  let observation =
    `Assoc
      [ "status", `String status
      ; "scope", `String "retained_task_ledger"
      ; "unreadable_rows", (if Result.is_error scan_result then `Null else `Int data.damaged)
      ; "unsupported_rows", (if Result.is_error scan_result then `Null else `Int data.unsupported)
      ; "matched_events", (if Result.is_error scan_result then `Null else `Int data.matched)
      ; "backlog_authority", `String authority
      ; "snapshot_only_count", (if snapshot_read then `Int count else `Null)
      ; "snapshot_only", `List (List.map snapshot_json shown)
      ; "snapshot_truncated", (if snapshot_read then `Bool (count > limit) else `Null)
      ]
  in
  { events; observation; more = data.matched > limit; incomplete }
;;

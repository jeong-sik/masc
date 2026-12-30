module Names = Map.Make (String)
module Keepers = Map.Make (String)
module Cursors = Set.Make (String)

(* An owner can also learn a label from the workspace's name store.
   Only Slack's explicit channel facts can change the second field. *)
type entry = { name : string option; confirmed : bool }

type check_failure = Deadline | Lookup_unavailable | Lookup_refused | Unconfirmed

let failure_code = function
  | Deadline -> "deadline"
  | Lookup_unavailable -> "lookup_unavailable"
  | Lookup_refused -> "lookup_refused"
  | Unconfirmed -> "unconfirmed"

type mention_check =
  { failed_at : float
  ; reason : check_failure
  ; received_at : float option
  }

type observation = { base_path : string; event_id : string; check : mention_check }

(* Each opening owns a fresh map, even if both the Keeper and the workspace
   are unchanged. An outstanding read can only write to the map it started on. *)
type directory =
  { keeper_name : string
  ; team_id : string
  ; names : entry Names.t Atomic.t
  ; failure : observation option Atomic.t
  }

let running : directory Keepers.t Atomic.t = Atomic.make Keepers.empty

let rec update cell change =
  let seen = Atomic.get cell in
  if not (Atomic.compare_and_set cell seen (change seen)) then update cell change

let open_app ~keeper_name ~team_id =
  let app = { keeper_name; team_id; names = Atomic.make Names.empty; failure = Atomic.make None } in
  update running (Keepers.add keeper_name app);
  app

let close app =
  update running (Keepers.update app.keeper_name (function
    | Some current when current.names == app.names -> None
    | other -> other))

let current keeper_name = Keepers.find_opt keeper_name (Atomic.get running)

let for_app ~keeper_name ~team_id =
  match current keeper_name with
  | Some app when String.equal app.team_id team_id -> Some app
  | Some _ | None -> None

let note_failure app ~base_path ~event_id ~at reason =
  let check = { failed_at = at; reason; received_at = None } in
  Atomic.set app.failure (Some { base_path; event_id; check })

let rec note_receipt app ~base_path ~event_id =
  match Atomic.get app.failure with
  | Some ({ check = { received_at = None; _ } as check; _ } as last) as before
    when String.equal last.event_id event_id && String.equal last.base_path base_path ->
    let received_at = Some (Unix.gettimeofday ()) (* NDT-OK: receipt observation only *) in
    let after = Some { last with check = { check with received_at } } in
    if not (Atomic.compare_and_set app.failure before after) then
      note_receipt app ~base_path ~event_id
  | None | Some _ -> ()

let last_check ~base_path ~keeper_name =
  match Option.bind (current keeper_name) (fun app -> Atomic.get app.failure) with
  | Some last when String.equal last.base_path base_path -> Some last.check
  | Some _ | None -> None

let add ~channel_id ~name ~confirmed names =
  if String.equal channel_id "" || (Option.is_none name && not confirmed) then names
  else
    Names.update channel_id (function
      | None -> Some { name; confirmed }
      | Some old ->
        let name = match name with Some _ -> name | None -> old.name in
        Some { name; confirmed = confirmed || old.confirmed })
      names

let remember app ~channel_id ~name =
  let name = Keeper_connector_names.sanitize_display_name name in
  update app.names (add ~channel_id:(String.trim channel_id) ~name ~confirmed:false)

type channel_evidence = Excluded | Label_only | Confirmed

let evidence (info : Slack_rest_client.conversation_info_ok) =
  if not (Slack_identifier.channel info.channel_id) then Excluded
  else
    match info.is_im, info.is_mpim with
    | Some true, _ | _, Some true -> Excluded
    | Some false, Some false -> Confirmed
    | None, _ | _, None -> Label_only

let confirmed_channel app ~channel_id =
  Option.exists (fun entry -> entry.confirmed) (Names.find_opt channel_id (Atomic.get app.names))

let confirm_channel app ~channel_id (info : Slack_rest_client.conversation_info_ok) =
  let confirmed = String.equal info.channel_id channel_id && evidence info = Confirmed in
  if confirmed then update app.names (add ~channel_id ~name:None ~confirmed);
  confirmed

let learn_conversation names (info : Slack_rest_client.conversation_info_ok) =
  match evidence info with
  | Excluded -> names
  | (Label_only | Confirmed) as kind ->
    let name = Option.bind info.channel_name Keeper_connector_names.sanitize_display_name in
    add ~channel_id:info.channel_id ~name ~confirmed:(kind = Confirmed) names

let lookup app ~channel_id =
  Option.bind (Names.find_opt channel_id (Atomic.get app.names)) (fun entry -> entry.name)

let recall ~keeper_name ~channel_id =
  Option.bind (current keeper_name) (fun app -> lookup app ~channel_id)

let by_name (id_a, name_a) (id_b, name_b) =
  match String.compare name_a name_b with
  | 0 -> String.compare id_a id_b
  | order -> order

let channels ~keeper_name =
  match current keeper_name with
  | None -> []
  | Some app ->
    Atomic.get app.names
    |> Names.to_seq
    |> Seq.filter_map (fun (id, entry) -> Option.map (fun name -> id, name) entry.name)
    |> List.of_seq
    |> List.sort by_name

let type_label = function
  | Slack_rest_client.Public_channel -> "public channels"
  | Slack_rest_client.Private_channel -> "private channels"

let learn app ~conversation_types ~fetch_page =
  List.iter
    (fun types ->
       let rec read_from seen cursor =
         match fetch_page ~types ~cursor with
         | Error error ->
           Log.Keeper.warn "slack: the Slack app of keeper=%s could not read the names of its %s: %s"
             app.keeper_name (type_label types)
             (Format.asprintf "%a" Slack_rest_client.pp_error error)
         | Ok { Slack_rest_client.channels; next_cursor } ->
           update app.names (fun names -> List.fold_left learn_conversation names channels);
           (match next_cursor with
            | Some next when Cursors.mem next seen ->
              Log.Keeper.warn "slack: repeated cursor reading %s for keeper=%s"
                (type_label types) app.keeper_name
            | Some next -> read_from (Cursors.add next seen) next_cursor
            | None -> ())
       in
       read_from Cursors.empty None)
    conversation_types

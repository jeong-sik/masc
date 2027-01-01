module Binding = Lane_webhook_binding
module Store = Lane_webhook_ingress_store
module Context = Lane_webhook_turn_context
module Pull = Lane_webhook_public_pull

type batch = {
  read : slug:string -> number:int -> Github_http.public_read;
  observed : (string * int, Pull.observation) Hashtbl.t;
}

let batch ?get () =
  {read = Github_http.public_pulls ?get (); observed = Hashtbl.create 1}

type content = Body of string | Facts of Yojson.Safe.t
type t = { content : content; writers : Outside_text_writer.identity list }

(* Seven days to 2026-12-22 held 14,242 webhook reads by Keepers: half were
   564 bytes or less and 99% were 732 or less. *)
let max_body_bytes = 4096

let observe batch request ~still_owned =
  let (slug,number) as key = Pull.target request in
  match Hashtbl.find_opt batch.observed key with
  | Some answer -> Some answer
  | None ->
    let response = batch.read ~slug ~number in
    let answer = Pull.observation request ~observed_at:(Time_compat.now ()) response in
    (* Only the public facts are shared. An external read may have
       suspended while the grant or the connection was replaced. *)
    Hashtbl.add batch.observed key answer;
    if still_owned () then Some answer else None

let selected batch context ~still_owned (row : Store.row) evidence =
  let facts = match row.source with
    | Store.Test_signal -> Some (`Assoc ["status", `String "test_signal"])
    | Sender _ ->
        let event = match row.context with
          | Lane_webhook_wire.Github_event event -> Some event
          | Plain | Cloud_event _ -> None in
        let payload = Yojson.Safe.Util.member "payload" evidence in
        match Context.project context ~event ~payload with
        | Local facts -> Some facts
        | Observe_pull request ->
          Option.map (Context.observed request) (observe batch request ~still_owned) in
  (* The opaque delivery header, raw body and external prose stay behind the
     evidence tool. The host event ID is the join key even in a shared turn. *)
  Option.map (fun context ->
    Facts (`Assoc ["event_id", `String row.event_id; "received_at", `Float row.observed_at; "context", context])) facts

let read batch ~base_path ~keeper_name ~event_id =
  if not (Store.is_event_id event_id) then None else
  let config = Workspace.default_config base_path in
  let access = Lane_addon_sources.Keeper keeper_name in
  match Store.evidence ~decode:Lane_webhook_wire.payload ~config ~access ~event_id with
  | Ok None -> None
  | Error unread ->
      Log.Keeper.emit Log.Warn ~keeper_name
        (Printf.sprintf "webhook %s could not be read for its work row: %s" event_id
           (Store.body_unread_to_string unread));
      None
  | Ok (Some (row, evidence)) ->
      let origin = row.origin in
      let unavailable cause =
        Log.Keeper.emit Log.Warn ~keeper_name
          (Printf.sprintf "webhook %s: %s" event_id (Binding.error_to_string cause));
        None in
      (* A connection or signing key can change between two deliveries
         even when they share the same public PR observation. *)
      let current () =
        match Binding.resolve_turn_policy ~config
                ~installation_id:origin.installation_id ~binding_id:origin.binding_id with
        | Error cause -> unavailable cause
        | Ok Binding.Evidence_only -> None
        | Ok (Inline {authority_revision; input}) ->
            if String.equal authority_revision origin.authority_revision then Some input
            else unavailable Binding.Authority_changed in
      let content = match current () with
        | None -> None
        | Some Binding.Whole_body ->
            let text = Yojson.Safe.to_string evidence in
            if String.length text <= max_body_bytes then Some (Body text) else None
        | Some (Project context) ->
            let still_owned () =
              Option.is_some (current ()) &&
              match Store.owned_body ~config ~access ~event_id with
              | Ok (Some (same, _)) -> String.equal same.revision row.revision
              | Ok None | Error _ -> false in
            selected batch context ~still_owned row evidence in
      Option.map (fun content ->
        {content; writers = Outside_text_laws.addon_writers [origin.installation_id, origin.output_id]})
        content

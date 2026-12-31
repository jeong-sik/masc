module Binding = Lane_webhook_binding
module Store = Lane_webhook_ingress_store
module Context = Lane_webhook_turn_context

type batch = {
  observations : Context.batch;
  policies : (string * string * string, (Binding.turn_policy, Binding.error) result) Hashtbl.t;
}

let batch ?get () =
  {observations = Context.batch ?get (); policies = Hashtbl.create 1}

type content = Body of string | Facts of Yojson.Safe.t
type t = { content : content; writers : Outside_text_writer.identity list }

(* Seven days to 2026-12-22 held 14,242 webhook reads by Keepers: half were
   564 bytes or less and 99% were 732 or less. *)
let max_body_bytes = 4096

(* Keep no signing key in the intake. The authority revision includes the
   input policy, the principal, the source port and the signing credential.
   A changed declaration must never project an old payload under new rules. *)
let policy batch ~config (origin : Store.origin) =
  let installation_id = origin.installation_id and binding_id = origin.binding_id in
  let key = config.Workspace.base_path, installation_id, binding_id in
  match Hashtbl.find_opt batch.policies key with
  | Some result -> result
  | None ->
      let result = Binding.resolve_turn_policy ~config ~installation_id ~binding_id in
      Hashtbl.add batch.policies key result;
      result

let selected batch context ~after_read (row : Store.row) evidence =
  let event = match row.context with
    | Lane_webhook_wire.Github_event event -> Some event
    | Plain | Cloud_event _ -> None in
  let facts = match row.source with
    | Store.Test_signal -> `Assoc ["status", `String "test_signal"]
    | Sender _ ->
        let payload = Yojson.Safe.Util.member "payload" evidence in
        Context.describe batch.observations context ~after_read ~event ~payload in
  (* The opaque delivery header, raw body and external prose stay behind the
     evidence tool. The host event ID is the join key even in a shared turn. *)
  Facts (`Assoc ["event_id", `String row.event_id; "received_at", `Float row.observed_at; "context", facts])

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
      let current () = match policy batch ~config origin with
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
            let looked_up = ref false in
            let after_read () =
              looked_up := true;
              Hashtbl.clear batch.policies in
            let result = selected batch context ~after_read row evidence in
            (* A remote read can suspend while the operator changes a grant
               or replaces the connection. Recheck both before handing over. *)
            if not !looked_up then Some result
            else if Option.is_none (current ()) then None
            else (match Store.owned_body ~config ~access ~event_id with
              | Ok (Some (same, _)) when String.equal same.revision row.revision -> Some result
              | Ok _ | Error _ -> None) in
      Option.map (fun content ->
        {content; writers = Outside_text_laws.addon_writers [origin.installation_id, origin.output_id]})
        content

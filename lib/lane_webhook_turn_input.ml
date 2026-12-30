module Binding = Lane_webhook_binding
module Store = Lane_webhook_ingress_store
module Context = Lane_webhook_turn_context
(* All optional lookups in one intake share one ordinary HTTP timeout.
   There is no credential, redirect or retry, including on a rate limit. *)
let public_get () =
  let module Http = Tool_local_runtime_http in
  let deadline = lazy (Monotonic_deadline.after ~seconds:(float_of_int Http.default_timeout_sec)) in
  fun ~url ->
    let timeout_sec = int_of_float (Monotonic_deadline.remaining_seconds (Lazy.force deadline)) in
    if timeout_sec = 0 then None else
    match Http.http_get_text_with_status_with_headers ~timeout_sec ~follow_redirects:false
            ~headers:["Accept", "application/json"; "User-Agent", "MASC"]
            ~max_response_bytes:Http.default_json_max_response_bytes url with
    | Ok (Some status, body) -> Some (status, body)
    | Ok (None, _) | Error _ -> None
    | exception (Unix.Unix_error _ | Sys_error _ | Eio.Io _) -> None

type batch = {
  observations : Context.batch;
  get : Context.get;
  policies : (string * string * string, (string * Context.t option) option) Hashtbl.t;
}

let batch ?(get = public_get ()) () =
  {observations = Context.batch (); get; policies = Hashtbl.create 1}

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
      let result = match Binding.resolve_inbound ~config ~installation_id ~binding_id with
        | Error _ -> None
        | Ok inbound ->
            let connection = Binding.inbound_connection inbound in
            Some (connection.authority_revision, Binding.turn_context inbound) in
      Hashtbl.add batch.policies key result;
      result

let original (origin : Store.origin) evidence =
  match origin.protocol with
  | Lane_webhook_config.Masc_v1 ->
      let text = Yojson.Safe.to_string evidence in
      if String.length text <= max_body_bytes then Some (Body text) else None
  | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1
  | Vercel_v1 | Cloudevents_v1 | Cloudevents_hmac_v1 | Hmac_sha256_v1 | Bearer_v1 -> None

let selected batch context ~get (row : Store.row) evidence =
  let event = match row.context with
    | Lane_webhook_wire.Github_event event -> Some event
    | Plain | Cloud_event _ -> None in
  let facts = match row.source with
    | Store.Test_signal -> `Assoc ["status", `String "test_signal"]
    | Sender _ ->
        let payload = Yojson.Safe.Util.member "payload" evidence in
        Context.describe batch.observations context ~get ~event ~payload in
  (* The opaque delivery header, raw body and external prose stay behind the
     evidence tool. The host event ID is the join key even in a shared turn. *)
  Facts (`Assoc ["event_id", `String row.event_id; "context", facts])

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
      let current () = match policy batch ~config origin with
        | Some (revision, context) when String.equal revision origin.authority_revision -> Some context
        | None | Some _ -> None in
      let content = match current () with
        | Some None -> original origin evidence
        | Some (Some context) ->
            let looked_up = ref false in
            let get ~url =
              let answer = batch.get ~url in
              looked_up := true;
              Hashtbl.clear batch.policies;
              answer in
            let result = selected batch context ~get row evidence in
            (* A remote read can suspend while the operator changes a grant
               or replaces the connection. Recheck both before handing over. *)
            if not !looked_up then Some result
            else if Option.is_none (current ()) then None
            else (match Store.owned_body ~config ~access ~event_id with
              | Ok (Some (same, _)) when String.equal same.revision row.revision -> Some result
              | Ok _ | Error _ -> None)
        | None ->
            Log.Keeper.emit Log.Warn ~keeper_name
              (Printf.sprintf "webhook %s: original binding no longer available" event_id);
            None in
      Option.map (fun content ->
        {content; writers = Outside_text_laws.addon_writers [origin.installation_id, origin.output_id]})
        content

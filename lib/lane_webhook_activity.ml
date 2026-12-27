module Store = Lane_webhook_ingress_store
module Cloud = Lane_webhook_cloudevent
module A = External_activity

(* Never put the subject, data, request identifiers, arbitrary extensions
   or credentials on a list page. Retain a scoped key for a source whose
   display name is unavailable, without shortening the filter identity. *)
let label value =
  if value = "" || not (String.for_all (function
    | 'a'..'z' | 'A'..'Z' | '0'..'9' | '.' | ':' | '/' | '_' | '-' | '~' -> true
    | _ -> false) value)
     || String.starts_with ~prefix:"//" value
     || String.contains value ':' && String.contains value '/'
     || Secret_patterns.has_secret_token_shape value
     || not (String.equal (Observability_redact.redact_preview value) value)
  then `Null else `String value

let occurrence (row:Store.row) = match row.context with
  | Plain -> []
  | Github_event event -> ["github_event", label (Lane_webhook_github_event.to_string event)]
  | Cloud_event context ->
      let name = Cloud.source context in
      let key = Yojson.Safe.to_string (`List [`String row.origin.installation_id;
        `String row.origin.binding_id; `String name]) |> Agent_core_sha256.hex in
      let mode = match Cloud.mode context with Structured -> "structured" | Binary -> "binary" in
      let at = match Cloud.occurred_at context with Some value -> `Float value | None -> `Null in
      ["cloud_event", `Assoc ["mode",`String mode; "type",label (Cloud.event_type context);
        "source",label name; "source_key",`String key; "occurred_at",at]]

let summary (row:Store.row) (latest:Store.attempt) =
  External_activity_arrival.to_json ~first_at:row.observed_at
    { count = latest.number; last_at = latest.at; occurrence = occurrence row }

let report () = Log.Keeper.warn "webhook delivery metadata unavailable"

let enrich_receipt ~config ~(row:Store.row) json =
  match json with
  | `Assoc fields when List.assoc_opt "event_id" fields = Some (`String row.event_id) ->
      (match Store.recent_attempts ~config ~row ~limit:A.page_size with
       | Error _ -> report (); json
       | Ok [] -> json
       | Ok (last::_ as attempts) ->
           let encode (a:Store.attempt) = `Assoc ["number",`Int a.number; "at",`Float a.at] in
           `Assoc (("delivery",summary row last)::("attempts",`List (List.map encode attempts))::fields))
  | _ -> json

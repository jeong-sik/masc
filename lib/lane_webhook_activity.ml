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

let summary (row:Store.row) (latest:Store.attempt) =
  let occurrence = match row.context with
    | Plain -> []
    | Github_event event -> ["github_event", label (Lane_webhook_github_event.to_string event)]
    | Cloud_event context ->
        let name = Cloud.source context in
        let key = Yojson.Safe.to_string (`List [`String row.origin.installation_id;
          `String row.origin.binding_id; `String name]) |> Patchbay_addon_chain.sha256_hex in
        let mode = match Cloud.mode context with Structured -> "structured" | Binary -> "binary" in
        let at = match Cloud.occurred_at context with Some value -> `Float value | None -> `Null in
        ["cloud_event", `Assoc ["mode",`String mode; "type",label (Cloud.event_type context);
          "source",label name; "source_key",`String key; "occurred_at",at]] in
  `Assoc (["count",`Int latest.number; "first_at",`Float row.observed_at;
           "last_at",`Float latest.at] @ occurrence)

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

let receipt = function
  | `Assoc fields when List.assoc_opt "kind" fields = Some (`String "webhook_in")
                       && List.assoc_opt "service" fields = Some (`String "webhook") ->
      (match List.assoc_opt "receipt_id" fields with
       | Some (`String id) when Store.is_event_id id -> Some id
       | _ -> None)
  | _ -> None

let matches (row:Store.row) fields =
  let keeper = match row.origin.identity with Keeper name -> `String name | Installation -> `Null in
  List.assoc_opt "keeper" fields = Some keeper
  && List.assoc_opt "installation" fields = Some (`String row.origin.installation_id)
  && List.assoc_opt "label" fields = Some (`String row.origin.binding_id)
  && List.assoc_opt "ts" fields = Some (`Float row.observed_at)

let enrich_page ~config ~operator ~readers json =
  match json with
  | `Assoc fields ->
      (match List.assoc_opt "entries" fields with
       | Some (`List entries) ->
           let event_ids = List.filter_map receipt entries in
           let can_read_keeper ~name ~principal = List.mem (A.Keeper {name;principal}) readers in
           let operator = operator && List.mem A.Installation readers in
           (match Store.visible_receipts ~config ~operator ~can_read_keeper ~event_ids with
            | Error _ -> report (); json
            | Ok [] -> json
            | Ok receipts ->
                let by_id = Hashtbl.create (List.length receipts) in
                List.iter (fun ((row:Store.row),last) -> Hashtbl.add by_id row.event_id (row,last)) receipts;
                let enrich item =
                  match item, Option.bind (receipt item) (Hashtbl.find_opt by_id) with
                  | `Assoc values, Some (row,last) when matches row values ->
                      `Assoc (("delivery",summary row last)::values)
                  | _ -> item in
                `Assoc (List.map (function
                  | "entries",_ -> "entries",`List (List.map enrich entries)
                  | pair -> pair) fields))
       | _ -> json)
  | _ -> json

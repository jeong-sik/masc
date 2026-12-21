module Schema = Gql_field_error.Schema
module P = Graphql_hive_publisher
module S = Graphql_hive_settings
module W = Graphql_hive_schema_publish

type off_reason =
  | Settings_off
  | No_stamped_commit
  | Not_started

type publish =
  | Off of off_reason
  | Status of P.status

type snapshot =
  { settings : S.t option
  ; publish : publish
  }

let publish_of settings running =
  match settings with
  | None
  | Some S.Absent
  | Some (S.Refused _)
  | Some (S.Configured { publish = S.Off _; _ }) -> Off Settings_off
  | Some (S.Configured { publish = S.On _; _ }) ->
    (match running with
     | P.Not_started -> Off Not_started
     | P.No_stamped_commit -> Off No_stamped_commit
     | P.Started read ->
       (match read () with
        | None -> Off Not_started
        | Some status -> Status status))
;;

let snapshot () =
  let settings = S.current () in
  { settings; publish = publish_of settings (P.running ()) }
;;

type settings_state =
  | Not_read
  | Absent
  | Refused
  | Configured

let settings_state = function
  | None -> Not_read
  | Some S.Absent -> Absent
  | Some (S.Refused _) -> Refused
  | Some (S.Configured _) -> Configured
;;

let http_too_many_requests = 429

type retry_kind =
  | No_response
  | Server_error
  | Rate_limited
  | Publish_busy

let retry_kind : W.retry_reason -> retry_kind * int option = function
  | W.No_response _ -> No_response, None
  | W.Server_error status -> Server_error, Some status
  | W.Rate_limited -> Rate_limited, Some http_too_many_requests
  | W.Publish_busy _ -> Publish_busy, None
;;

type stop_kind =
  | Refused_status
  | Errors_in_body
  | Rejected
  | Unknown_typename
  | Unreadable_body
  | Answer_too_large
  | Not_sent

let stop_kind : W.stop_reason -> stop_kind * int option = function
  | W.Refused_status { status; _ } -> Refused_status, Some status
  | W.Errors_in_body _ -> Errors_in_body, None
  | W.Rejected _ -> Rejected, None
  | W.Unknown_typename _ -> Unknown_typename, None
  | W.Unreadable_body -> Unreadable_body, None
  | W.Answer_too_large { status; _ } -> Answer_too_large, Some status
  | W.Not_sent _ -> Not_sent, None
;;

let enum name values =
  Schema.enum name
    ~values:(List.map (fun (label, value) -> Schema.enum_value label ~value) values)
;;

let status_type () =
  let req typ = Schema.non_null typ in
  let field name typ resolve = Schema.field name ~typ ~args:[] ~resolve:(fun _ v -> resolve v) in
  let off_reason_type =
    enum "GraphqlHivePublishOffReason"
      [ "SETTINGS", Settings_off; "NO_STAMPED_COMMIT", No_stamped_commit; "NOT_STARTED", Not_started ]
  in
  let retry_type =
    enum "GraphqlHiveRetryReason"
      [ "NO_RESPONSE", No_response; "SERVER_ERROR", Server_error
      ; "RATE_LIMITED", Rate_limited; "PUBLISH_BUSY", Publish_busy ]
  in
  let stop_type =
    enum "GraphqlHiveStopReason"
      [ "REFUSED_STATUS", Refused_status; "ERRORS_IN_BODY", Errors_in_body
      ; "REJECTED", Rejected; "UNKNOWN_TYPENAME", Unknown_typename
      ; "UNREADABLE_BODY", Unreadable_body; "ANSWER_TOO_LARGE", Answer_too_large
      ; "NOT_SENT", Not_sent ]
  in
  let settings_type =
    enum "GraphqlHiveSettingsState"
      [ "NOT_READ", Not_read; "ABSENT", Absent; "REFUSED", Refused; "CONFIGURED", Configured ]
  in
  let publish_type = Schema.union "GraphqlHivePublish" in
  let as_off =
    Schema.add_type publish_type
      (Schema.obj "GraphqlHivePublishOff"
         ~fields:[ field "offReason" (req off_reason_type) Fun.id ])
  in
  let as_waiting =
    Schema.add_type publish_type
      (Schema.obj "GraphqlHivePublishWaiting"
         ~fields:
           [ field "at" (req Schema.float) fst
           ; field "detail" (req Schema.string) snd ])
  in
  let as_skipped =
    Schema.add_type publish_type
      (Schema.obj "GraphqlHivePublishSkipped"
         ~fields:[ field "sdlSha256" (req Schema.string) (fun (p : P.pair) -> p.sdl_sha256) ])
  in
  let as_published =
    Schema.add_type publish_type
      (Schema.obj "GraphqlHivePublishPublished"
         ~fields:
           [ field "at" (req Schema.float) (fun (at, _, _, _, _) -> at)
           ; field "initial" (req Schema.bool) (fun (_, initial, _, _, _) -> initial)
           ; field "valid" (req Schema.bool) (fun (_, _, valid, _, _) -> valid)
           ; field "link" Schema.string (fun (_, _, _, link, _) -> link)
           ; field "pairWriteError" Schema.string (fun (_, _, _, _, error) -> error) ])
  in
  let as_retrying =
    Schema.add_type publish_type
      (Schema.obj "GraphqlHivePublishRetrying"
         ~fields:
           [ field "at" (req Schema.float) (fun (at, _, _) -> at)
           ; field "retryReason" (req retry_type) (fun (_, reason, _) -> fst (retry_kind reason))
           ; field "httpStatus" Schema.int (fun (_, reason, _) -> snd (retry_kind reason))
           ; field "nextInSeconds" (req Schema.float) (fun (_, _, next) -> next)
           ; field "detail" (req Schema.string) (fun (_, reason, _) ->
               W.retry_reason_to_string reason) ])
  in
  let as_stopped =
    Schema.add_type publish_type
      (Schema.obj "GraphqlHivePublishStopped"
         ~fields:
           [ field "at" (req Schema.float) fst
           ; field "stopReason" (req stop_type) (fun (_, reason) -> fst (stop_kind reason))
           ; field "httpStatus" Schema.int (fun (_, reason) -> snd (stop_kind reason))
           ; field "detail" (req Schema.string) (fun (_, reason) ->
               W.stop_reason_to_string reason) ])
  in
  let wrap = function
    | Off reason -> as_off reason
    | Status (P.Waiting_for_token { at; reason }) -> as_waiting (at, reason)
    | Status (P.Skipped pair) -> as_skipped pair
    | Status (P.Published { at; initial; valid; link; pair_write_error }) ->
      as_published (at, initial, valid, link, pair_write_error)
    | Status (P.Retrying { at; reason; next_in_seconds }) -> as_retrying (at, reason, next_in_seconds)
    | Status (P.Stopped { at; reason }) -> as_stopped (at, reason)
  in
  Schema.obj "GraphqlHiveStatus"
    ~fields:
      [ field "settings" (req settings_type) (fun s -> settings_state s.settings)
      ; field "target" Schema.string (fun s ->
          match s.settings with
          | Some (S.Configured { target; _ }) -> Some (S.Target.to_string target)
          | None | Some S.Absent | Some (S.Refused _) -> None)
      ; field "settingsProblems" (req (Schema.list (req Schema.string))) (fun s ->
          match s.settings with
          | None -> []
          | Some settings -> S.problems settings)
      ; field "publish" (req publish_type) (fun s -> wrap s.publish) ]
;;

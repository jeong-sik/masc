module Schema = Gql_field_error.Schema
module P = Graphql_hive_publisher
module S = Graphql_hive_settings
module W = Graphql_hive_schema_publish

type off_reason =
  | Settings_off
  | No_stamped_commit
  | Not_started
[@@deriving enumerate]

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
[@@deriving enumerate]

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
[@@deriving enumerate]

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
[@@deriving enumerate]

let stop_kind : W.stop_reason -> stop_kind * int option = function
  | W.Refused_status { status; _ } -> Refused_status, Some status
  | W.Errors_in_body _ -> Errors_in_body, None
  | W.Rejected _ -> Rejected, None
  | W.Unknown_typename _ -> Unknown_typename, None
  | W.Unreadable_body -> Unreadable_body, None
  | W.Answer_too_large { status; _ } -> Answer_too_large, Some status
  | W.Not_sent _ -> Not_sent, None
;;

(* Each enum's values come from its derived list and its name function, so
   a new constructor is a build error until it has a wire name. *)
let off_reason_name = function
  | Settings_off -> "SETTINGS"
  | No_stamped_commit -> "NO_STAMPED_COMMIT"
  | Not_started -> "NOT_STARTED"
;;

let settings_state_name = function
  | Not_read -> "NOT_READ"
  | Absent -> "ABSENT"
  | Refused -> "REFUSED"
  | Configured -> "CONFIGURED"
;;

let retry_kind_name = function
  | No_response -> "NO_RESPONSE"
  | Server_error -> "SERVER_ERROR"
  | Rate_limited -> "RATE_LIMITED"
  | Publish_busy -> "PUBLISH_BUSY"
;;

let stop_kind_name = function
  | Refused_status -> "REFUSED_STATUS"
  | Errors_in_body -> "ERRORS_IN_BODY"
  | Rejected -> "REJECTED"
  | Unknown_typename -> "UNKNOWN_TYPENAME"
  | Unreadable_body -> "UNREADABLE_BODY"
  | Answer_too_large -> "ANSWER_TOO_LARGE"
  | Not_sent -> "NOT_SENT"
;;

let enum name name_of all =
  Schema.enum name ~values:(List.map (fun v -> Schema.enum_value (name_of v) ~value:v) all)
;;

let status_type () =
  let req typ = Schema.non_null typ in
  let field name typ resolve = Schema.field name ~typ ~args:[] ~resolve:(fun _ v -> resolve v) in
  let off_reason_type = enum "GraphqlHivePublishOffReason" off_reason_name all_of_off_reason in
  let retry_type = enum "GraphqlHiveRetryReason" retry_kind_name all_of_retry_kind in
  let stop_type = enum "GraphqlHiveStopReason" stop_kind_name all_of_stop_kind in
  let settings_type = enum "GraphqlHiveSettingsState" settings_state_name all_of_settings_state in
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

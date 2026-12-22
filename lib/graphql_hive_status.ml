module Schema = Gql_field_error.Schema
module P = Graphql_hive_publisher
module S = Graphql_hive_settings
module W = Graphql_hive_schema_publish
module R = Graphql_hive_usage_reporter
module A = Graphql_hive_app_deployer

type off_reason =
  | Settings_off
  | No_stamped_commit
  | Not_started
[@@deriving enumerate]

type publish =
  | Off of off_reason
  | Status of P.status
  | Ended of Graphql_hive_fiber.ended

type usage_off_reason =
  | Usage_settings_off
  | Usage_not_started
[@@deriving enumerate]

type usage =
  | Usage_off of usage_off_reason
  | Usage_token_unread of string
  | Usage_running of R.status
  | Usage_ended of Graphql_hive_fiber.ended

type snapshot =
  { settings : S.t option
  ; publish : publish
  ; deployment : A.status option
  ; usage : usage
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
        | Some status -> Status status)
     | P.Ended ended -> Ended ended)
;;

let deployment_of publish read =
  match publish with
  | Status (P.Skipped _ | P.Published _) -> read ()
  | Status (P.Waiting_for_token _ | P.Retrying _ | P.Stopped _) | Off _ | Ended _ -> None
;;

let usage_of settings running =
  match R.enabled settings with
  | None -> Usage_off Usage_settings_off
  | Some _ ->
    (match running with
     | R.Not_started -> Usage_off Usage_not_started
     | R.Token_unread reason -> Usage_token_unread reason
     | R.Started read -> Usage_running (read ())
     | R.Ended ended -> Usage_ended ended)
;;

let snapshot () =
  let settings = S.current () in
  let publish = publish_of settings (P.running ()) in
  { settings
  ; publish
  ; deployment = deployment_of publish A.current
  ; usage = usage_of settings (R.running ())
  }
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

let stop_kind : _ W.stop_reason -> stop_kind * int option = function
  | W.Refused_status { status; _ } -> Refused_status, Some status
  | W.Errors_in_body _ -> Errors_in_body, None
  | W.Rejected _ -> Rejected, None
  | W.Unknown_typename _ -> Unknown_typename, None
  | W.Unreadable_body -> Unreadable_body, None
  | W.Answer_too_large { status; _ } -> Answer_too_large, Some status
  | W.Not_sent _ -> Not_sent, None
;;

type usage_mode =
  | Usage_sending
  | Usage_retrying
  | Usage_rate_limited
  | Usage_waiting_for_token
  | Usage_stopped_until_new_record
  | Usage_stopped_until_restart
[@@deriving enumerate]

let usage_mode : unit R.mode -> usage_mode = function
  | R.Sending -> Usage_sending
  | R.Retrying _ -> Usage_retrying
  | R.Rate_limited -> Usage_rate_limited
  | R.Waiting_for_token _ -> Usage_waiting_for_token
  | R.Stopped_until_new_record _ -> Usage_stopped_until_new_record
  | R.Stopped_until_restart _ -> Usage_stopped_until_restart
;;

type usage_failure_kind =
  | Usage_no_response
  | Usage_server_error
  | Usage_quota_exceeded
  | Usage_refused_status
  | Usage_answer_too_large
  | Usage_not_sent
  | Usage_unreadable_answer
  | Usage_count_mismatch
[@@deriving enumerate]

let http_ok = 200

let usage_failure_kind : R.failure -> usage_failure_kind * int option = function
  | R.Will_retry (R.No_response _) -> Usage_no_response, None
  | R.Will_retry (R.Server_error status) -> Usage_server_error, Some status
  | R.Quota_exceeded -> Usage_quota_exceeded, Some http_too_many_requests
  | R.Stopped (R.Refused { status; body = _ }) -> Usage_refused_status, Some status
  | R.Stopped (R.Answer_too_large { status; limit = _ }) -> Usage_answer_too_large, Some status
  | R.Stopped (R.Not_sent _) -> Usage_not_sent, None
  | R.Stopped (R.Unreadable_answer _) -> Usage_unreadable_answer, Some http_ok
  | R.Stopped (R.Count_mismatch _) -> Usage_count_mismatch, Some http_ok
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

let usage_off_reason_name = function
  | Usage_settings_off -> "SETTINGS"
  | Usage_not_started -> "NOT_STARTED"
;;

let usage_mode_name = function
  | Usage_sending -> "SENDING"
  | Usage_retrying -> "RETRYING"
  | Usage_rate_limited -> "RATE_LIMITED"
  | Usage_waiting_for_token -> "WAITING_FOR_TOKEN"
  | Usage_stopped_until_new_record -> "STOPPED_UNTIL_NEW_RECORD"
  | Usage_stopped_until_restart -> "STOPPED_UNTIL_RESTART"
;;

let usage_failure_kind_name = function
  | Usage_no_response -> "NO_RESPONSE"
  | Usage_server_error -> "SERVER_ERROR"
  | Usage_quota_exceeded -> "RATE_LIMITED"
  | Usage_refused_status -> "REFUSED_STATUS"
  | Usage_answer_too_large -> "ANSWER_TOO_LARGE"
  | Usage_not_sent -> "NOT_SENT"
  | Usage_unreadable_answer -> "UNREADABLE_ANSWER"
  | Usage_count_mismatch -> "COUNT_MISMATCH"
;;

let enum name name_of all =
  Schema.enum name ~values:(List.map (fun v -> Schema.enum_value (name_of v) ~value:v) all)
;;

let req typ = Schema.non_null typ
let field name typ resolve = Schema.field name ~typ ~args:[] ~resolve:(fun _ v -> resolve v)

(* A layer's fiber that died: when, and the exception. Each union has its own
   member, as GraphQL types belong to one union's reading. *)
let ended_type name =
  Schema.obj name
    ~fields:
      [ field "at" (req Schema.float) (fun (ended : Graphql_hive_fiber.ended) -> ended.at)
      ; field "detail" (req Schema.string) (fun (ended : Graphql_hive_fiber.ended) -> ended.error) ]
;;

(* Layer 3 (RFC §3.4 "상태"): off, no token at start, the buffer's
   counts and times, or the fiber's end. In a stop or a retry,
   [lastFailure] is the answer that put it there. *)
let usage_type () =
  let off_reason_type =
    enum "GraphqlHiveUsageOffReason" usage_off_reason_name all_of_usage_off_reason
  in
  let mode_type = enum "GraphqlHiveUsageMode" usage_mode_name all_of_usage_mode in
  let failure_reason_type =
    enum "GraphqlHiveUsageFailureReason" usage_failure_kind_name all_of_usage_failure_kind
  in
  let failure_type =
    Schema.obj "GraphqlHiveUsageFailure"
      ~fields:
        [ field "at" (req Schema.float) (fun (failed : R.failed) -> failed.at)
        ; field "failureReason" (req failure_reason_type) (fun (failed : R.failed) ->
            fst (usage_failure_kind failed.failure))
        ; field "httpStatus" Schema.int (fun (failed : R.failed) ->
            snd (usage_failure_kind failed.failure))
        ; field "detail" (req Schema.string) (fun (failed : R.failed) ->
            R.failure_to_string failed.failure) ]
  in
  let usage_type = Schema.union "GraphqlHiveUsage" in
  let as_off =
    Schema.add_type usage_type
      (Schema.obj "GraphqlHiveUsageOff" ~fields:[ field "offReason" (req off_reason_type) Fun.id ])
  in
  let as_token_unread =
    Schema.add_type usage_type
      (Schema.obj "GraphqlHiveUsageTokenUnread" ~fields:[ field "detail" (req Schema.string) Fun.id ])
  in
  let as_running =
    Schema.add_type usage_type
      (Schema.obj "GraphqlHiveUsageRunning"
         ~fields:
           [ field "startedAt" (req Schema.float) (fun (s : R.status) -> s.started_at)
           ; field "mode" (req mode_type) (fun (s : R.status) -> usage_mode s.mode)
           ; field "waitingReason" Schema.string (fun (s : R.status) ->
               match s.mode with
               | R.Waiting_for_token reason -> Some reason
               | R.Sending
               | R.Retrying _
               | R.Rate_limited
               | R.Stopped_until_new_record _
               | R.Stopped_until_restart _ -> None)
           ; field "sent" (req Schema.int) (fun (s : R.status) -> s.counts.sent)
           ; field "bufferFull" (req Schema.int) (fun (s : R.status) -> s.counts.buffer_full)
           ; field "hiveRejected" (req Schema.int) (fun (s : R.status) -> s.counts.hive_rejected)
           ; field "resultUnknown" (req Schema.int) (fun (s : R.status) -> s.counts.result_unknown)
           ; field "buffered" (req Schema.int) (fun (s : R.status) -> s.buffered)
           ; field "oldestUnsentAt" Schema.float (fun (s : R.status) -> s.oldest_unsent_at)
           ; field "lastSuccessAt" Schema.float (fun (s : R.status) -> s.last_success_at)
           ; field "lastFailure" failure_type (fun (s : R.status) -> s.last_failure) ])
  in
  let as_ended = Schema.add_type usage_type (ended_type "GraphqlHiveUsageEnded") in
  ( usage_type
  , function
    | Usage_off reason -> as_off reason
    | Usage_token_unread reason -> as_token_unread reason
    | Usage_running status -> as_running status
    | Usage_ended ended -> as_ended ended )
;;

(* Layer 4's upload (RFC §3.5 「올리기」). The retry and stop enums are layer
   1's: both read Hive's answers by one rule. *)
let deployment_type ~retry_type ~stop_type =
  let deployment_type = Schema.union "GraphqlHiveDeployment" in
  let member name fields = Schema.add_type deployment_type (Schema.obj name ~fields) in
  let as_no_documents =
    member "GraphqlHiveDeploymentNoDocuments" [ field "detail" (req Schema.string) Fun.id ]
  in
  let as_waiting =
    member
      "GraphqlHiveDeploymentWaiting"
      [ field "at" (req Schema.float) fst; field "detail" (req Schema.string) snd ]
  in
  let as_skipped =
    member
      "GraphqlHiveDeploymentSkipped"
      [ field "appVersion" (req Schema.string) (fun (p : A.pair) -> p.app_version) ]
  in
  let as_deployed =
    member
      "GraphqlHiveDeploymentDeployed"
      [ field "at" (req Schema.float) (fun (at, _, _, _) -> at)
      ; field "appVersion" (req Schema.string) (fun (_, version, _, _) -> version)
      ; field "documents" (req Schema.int) (fun (_, _, documents, _) -> documents)
      ; field "pairWriteError" Schema.string (fun (_, _, _, error) -> error)
      ]
  in
  let as_retired =
    member
      "GraphqlHiveDeploymentRetired"
      [ field "at" (req Schema.float) fst; field "appVersion" (req Schema.string) snd ]
  in
  let as_retrying =
    member
      "GraphqlHiveDeploymentRetrying"
      [ field "at" (req Schema.float) (fun (at, _, _) -> at)
      ; field "retryReason" (req retry_type) (fun (_, reason, _) -> fst (retry_kind reason))
      ; field "httpStatus" Schema.int (fun (_, reason, _) -> snd (retry_kind reason))
      ; field "nextInSeconds" (req Schema.float) (fun (_, _, next) -> next)
      ; field "detail" (req Schema.string) (fun (_, reason, _) ->
          W.retry_reason_to_string reason)
      ]
  in
  let as_stopped =
    member
      "GraphqlHiveDeploymentStopped"
      [ field "at" (req Schema.float) fst
      ; field "stopReason" (req stop_type) (fun (_, reason) -> fst (stop_kind reason))
      ; field "httpStatus" Schema.int (fun (_, reason) -> snd (stop_kind reason))
      ; field "detail" (req Schema.string) (fun (_, reason) ->
          Graphql_hive_app_deployment.stop_reason_to_string reason)
      ]
  in
  ( deployment_type
  , function
    | A.No_documents reason -> as_no_documents reason
    | A.Waiting_for_token { at; reason } -> as_waiting (at, reason)
    | A.Skipped pair -> as_skipped pair
    | A.Deployed { at; app_version; documents; pair_write_error } ->
      as_deployed (at, app_version, documents, pair_write_error)
    | A.Retired { at; app_version } -> as_retired (at, app_version)
    | A.Retrying { at; reason; next_in_seconds } -> as_retrying (at, reason, next_in_seconds)
    | A.Stopped { at; reason } -> as_stopped (at, reason) )
;;

let status_type () =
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
  let as_ended = Schema.add_type publish_type (ended_type "GraphqlHivePublishEnded") in
  let deployment_union, wrap_deployment = deployment_type ~retry_type ~stop_type in
  let usage_union, wrap_usage = usage_type () in
  let wrap = function
    | Off reason -> as_off reason
    | Status (P.Waiting_for_token { at; reason }) -> as_waiting (at, reason)
    | Status (P.Skipped pair) -> as_skipped pair
    | Status (P.Published { at; initial; valid; link; pair_write_error }) ->
      as_published (at, initial, valid, link, pair_write_error)
    | Status (P.Retrying { at; reason; next_in_seconds }) -> as_retrying (at, reason, next_in_seconds)
    | Status (P.Stopped { at; reason }) -> as_stopped (at, reason)
    | Ended ended -> as_ended ended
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
      ; field "publish" (req publish_type) (fun s -> wrap s.publish)
      ; field "deployment" deployment_union (fun s -> Option.map wrap_deployment s.deployment)
      ; field "usage" (req usage_union) (fun s -> wrap_usage s.usage) ]
;;

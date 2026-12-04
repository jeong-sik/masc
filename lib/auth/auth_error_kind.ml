(** Closed-enum classification of [Masc_domain.t] for auth-related logging
    and otel_metric_store metric labels.

    The string labels are stable contract for otel_metric_store dashboards and
    must round-trip through [to_string] / [of_string]. The variant is
    closed so that any new auth-relevant [Masc_domain.t] constructor that
    needs its own label requires an explicit code change here, not a
    silent fall-through to ["other"]. *)

type t =
  | Token_mismatch
  | Token_expired
  | Unauthorized
  | Forbidden
  | Agent_not_found
  | Io_error
  | Invalid_json
  | Other

let to_string = function
  | Token_mismatch -> "token_mismatch"
  | Token_expired -> "token_expired"
  | Unauthorized -> "unauthorized"
  | Forbidden -> "forbidden"
  | Agent_not_found -> "agent_not_found"
  | Io_error -> "io_error"
  | Invalid_json -> "invalid_json"
  | Other -> "other"

let of_string = function
  | "token_mismatch" -> Some Token_mismatch
  | "token_expired" -> Some Token_expired
  | "unauthorized" -> Some Unauthorized
  | "forbidden" -> Some Forbidden
  | "agent_not_found" -> Some Agent_not_found
  | "io_error" -> Some Io_error
  | "invalid_json" -> Some Invalid_json
  | "other" -> Some Other
  | _ -> None

let classify : Masc_domain.t -> t = function
  | Masc_domain.Auth (Masc_domain.Auth_error.InvalidToken _) -> Token_mismatch
  | Masc_domain.Auth (Masc_domain.Auth_error.TokenExpired _) -> Token_expired
  | Masc_domain.Auth (Masc_domain.Auth_error.Unauthorized _) -> Unauthorized
  | Masc_domain.Auth
      (Masc_domain.Auth_error.Forbidden _
      | Masc_domain.Auth_error.SameOriginBlocked) -> Forbidden
  | Masc_domain.Agent (Masc_domain.Agent_error.NotFound _) -> Agent_not_found
  | Masc_domain.System
      ( Masc_domain.System_error.IoError _
      | Masc_domain.System_error.StorageUnavailable _ ) -> Io_error
  (* Named rather than swept, so the closure this module documents is the one
     the compiler enforces: every Auth_error constructor is placed above, and a
     new one cannot reach [Other] without an edit here. The remaining families
     have no auth-relevant label of their own. *)
  | Masc_domain.Agent (Masc_domain.Agent_error.InvalidName _)
  | Masc_domain.System
      ( Masc_domain.System_error.NotInitialized
      | Masc_domain.System_error.ValidationError _
      | Masc_domain.System_error.StructuredValidation _
      | Masc_domain.System_error.LockContention _ )
  | Masc_domain.Task
      ( Masc_domain.Task_error.NotFound _
      | Masc_domain.Task_error.AlreadyClaimed _
      | Masc_domain.Task_error.TransitionRejected _
      | Masc_domain.Task_error.InvalidState _
      | Masc_domain.Task_error.BacklogVersionConflict _
      | Masc_domain.Task_error.InvalidId _
      | Masc_domain.Task_error.VerificationSuperseded _ ) ->
    Other

let all =
  [ Token_mismatch
  ; Token_expired
  ; Unauthorized
  ; Forbidden
  ; Agent_not_found
  ; Io_error
  ; Invalid_json
  ; Other
  ]

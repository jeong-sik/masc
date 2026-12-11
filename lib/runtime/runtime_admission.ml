type scope =
  | Endpoint_credential
  | Admission_account
[@@deriving enumerate]

type slots =
  { max_slots : int
  ; active : int
  ; available : int
  ; queue_length : int
  }

type t =
  { scope : scope
  ; declared_max : int option
  ; enforced_for_runtime : bool
  ; slots : slots option
  }

let scope_to_wire = function
  | Endpoint_credential -> "process_endpoint_credential"
  | Admission_account -> "process_admission_account"
;;

(* The admission scope a configuration's sends wait in: its named
   [admission_account], or its endpoint and credential. *)
let scope_of_config (config : Llm_provider.Provider_config.t) =
  match config.admission_account with
  | Some (_ : Llm_provider.Provider_config.Admission_account.t) -> Admission_account
  | None -> Endpoint_credential
;;

(* A scheduler's slots and queue, [None] when no scheduler answers. *)
let slots_of_snapshot : Llm_provider.Slot_scheduler.snapshot option -> slots option = function
  | None -> None
  | Some snapshot ->
    Some
      { max_slots = snapshot.max_slots
      ; active = snapshot.active
      ; available = snapshot.available
      ; queue_length = snapshot.queue_length
      }
;;

let of_runtime (rt : Runtime_instance.t) =
  match rt.execution with
  | Runtime_execution.Agent_core sealed ->
    let config = Runtime_account_access.api_declaration sealed in
    Some
      { scope = scope_of_config config
      ; declared_max = config.max_concurrent_requests
      ; enforced_for_runtime = Option.is_some config.max_concurrent_requests
      ; slots = slots_of_snapshot (Runtime_account_access.api_admission_snapshot sealed)
      }
  | Runtime_execution.Codex_app_server _
  | Runtime_execution.Claude_code _
  | Runtime_execution.Acp _ -> None
;;

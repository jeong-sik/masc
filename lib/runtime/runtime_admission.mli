(** What this process observes about how sends on a runtime are admitted: the
    scope they wait in, the declared concurrency cap, and the scheduler's
    slots. Only runtimes that call a provider API are admitted by this
    process; the others have none. *)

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
  ; slots : slots option  (** [None] when no scheduler answers. *)
  }

val scope_to_wire : scope -> string
(** [process_endpoint_credential] or [process_admission_account]. *)

val of_runtime : Runtime_instance.t -> t option

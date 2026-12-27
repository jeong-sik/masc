(** Why a Keeper turn failed or rested, chosen where the turn ends while its
    [Agent_core.Error.t] is still a typed value.

    The cause is for people reading the Pulse: it groups failures they can act
    on the same way. It does not decide retry, failover or rest; those read
    [Keeper_terminal_reason.failure_class]. The code spelling of an error
    ([Keeper_terminal_reason.code_of_core_error]) is never read back to choose
    a cause. *)

type t =
  | Authorization_refused
      (** The provider or masc refused who is calling: an auth or authorization
          error, a refused key, or an account refusal about permission. *)
  | Payment_required  (** The provider asked for payment. *)
  | Quota_exhausted  (** The provider's hard quota is spent. *)
  | Rate_limited  (** The provider asked to slow down. *)
  | Account_busy
      (** Another turn holds the shared account's call slot or seats. *)
  | Runtime_exhausted
      (** No runtime of the lane could be called: every candidate is inside a
          wait its provider stated. *)
  | Provider_unavailable
      (** The provider or its local client could not serve: overload, a server
          error, no capacity, a client that would not start or whose
          connection closed. *)
  | Context_overflow  (** The input did not fit the model's context or input limit. *)
  | Invalid_request  (** The provider refused the request as invalid or not found. *)
  | Response_unreadable
      (** The provider answered with something masc could not read or accept. *)
  | Provider_reported
      (** The provider reported an error or refusal of its own. *)
  | Network  (** The connection to the provider failed. *)
  | Timed_out  (** The provider did not answer in time. *)
  | Local_admission_timeout
      (** The request waited too long in masc's own queue or capacity wait and
          never reached the provider. *)
  | Config_invalid
      (** The Keeper, account or provider configuration is unusable. *)
  | Tool_or_agent  (** A tool, hook, MCP server or the agent loop failed. *)
  | Session_refused
      (** An official client session could not be continued. *)
  | Host_stopped  (** The host stopped the turn. *)
  | Failed_after_effect
      (** A provider attempt failed after an effect, and only the error's
          category was kept. *)
  | Internal  (** masc itself failed. *)
  | Opaque_internal
      (** An internal error whose typed carrier masc does not recognise. *)

val all : t list

val of_core_error : Agent_core.Error.t -> t

val to_wire : t -> string
(** Snake case of the constructor, e.g. ["authorization_refused"]. *)

val of_wire : string -> t option
(** [Some] only for a string {!to_wire} writes. *)

(* This module decides the account mode a server boots in.
   Every workspace boots in Multi_account mode (auto-bootstrapping on a fresh
   workspace with no mode event and an absent external store). A wrong answer
   boots a rolled-back or disabled installation unauthenticated. *)

(** The boot judgment of the account mode (unified Multi_account model).

    Every workspace runs in [Multi_account] mode. The [account_mode] of
    [config.json] may be absent or ["Multi_account"]; any other value is
    refused. The mode is decided once at boot from three things read before it:
    the request, the mode that the last mode event of the authorization log
    made, and the external high-water mark ({!Authz_high_water}). Every reason
    to refuse is returned, not only the first.

    It reads no file and writes none. {!Authz_boot_mode_read} reads the files,
    builds an {!input}, and says what the boot does with the answer. *)

(** The [account_mode] member of [config.json], read on its own so that a file
    whose other fields are wrong still says which mode it asks for. *)
type requested =
  | Not_set  (** No member, no file, or a file that is not a JSON object. *)
  | Requested of Masc_domain.account_mode
  | Unknown_value of string
      (** The member holds another value: [null], a number, an object, another
          case (including legacy ["Single_user"]), or it appears twice. The text
          is the JSON of the value, for the message only. *)

(** What the authorization log says about the mode. *)
type log_mode =
  | Log_unreadable of string
      (** The log exists and cannot be opened or checked. A last line that never
          ended is not this: it is cut when the log is opened. *)
  | No_mode_event
      (** No log, or a log with no lines. A log that holds records and no mode
          event is {!Log_unreadable}: a [Fresh_bootstrap] is its first record. *)
  | Made_multi_account  (** The last mode event is [Fresh_bootstrap] or [Reactivate]. *)
  | Made_off of Authz_state.t
      (** The last mode event is [Off]. Historical [Off] logs remain readable
          only so the boot refuses them fail-closed. *)

(** What the mode of a log that opened says. *)
val of_state : Authz_state.t -> log_mode

(** The external high-water mark. *)
type high_water =
  | Store_unreadable of string
      (** The install record or the external store it names exists and cannot be
          opened or read. *)
  | Judged of Authz_high_water.t

(** The other fields of [config.json], as the full decoder reads them. *)
type settings =
  | Settings_read of
      { enabled : bool
      ; require_token : bool
      }
  | Settings_unreadable of string
      (** The full decoder refused the file. *)

type input =
  { requested : requested
  ; log_mode : log_mode
  ; high_water : high_water
  ; settings : settings
  ; anonymous_mutations : bool
        (** [MASC_ALLOW_ANONYMOUS_MUTATIONS] is on. Always refused at boot. *)
  }

type mode =
  | Auto_bootstrap_ready
      (** Fresh workspace ([No_mode_event] + [Authz_high_water.Absent]) with
          valid auth settings and anonymous mutations off. Ready for
          {!Authz_activation.auto_bootstrap} or host-local
          [masc auth bootstrap]. *)
  | Multi_account
  | Multi_account_uncertain
      (** [Multi_account] with a high-water mark that is absent, does not match,
          or cannot be read: [AuthorizationUncertain] (design 8.2, 8.4). *)

type refusal =
  | Unknown_account_mode of string
  | Authorization_log_unreadable of string
  | Rewound_before_bootstrap
      (** No mode event, while the external store says that one was answered:
          a restore took the log back to before the bootstrap. *)
  | Accounts_turned_off
      (** The last mode event of the authorization log is [Off]. Single-user
          mode has been removed, so the workspace stays closed until recovered. *)
  | External_store_unreadable of string
      (** The install record or the external store cannot be read where the
          table needs to know whether the store holds an installation. *)
  | Auth_disabled_in_multi_account
  | Token_not_required_in_multi_account
  | Anonymous_mutations_in_multi_account
  | Auth_settings_unreadable_in_multi_account of string

(** Checks the [account_mode] field of [config.json] for callers that hold no
    lease. [Not_set] and [Requested Multi_account] are [Ok ()]; any other value
    is [Error (Unknown_account_mode _)]. *)
val check_requested : requested -> (unit, refusal) result

val judge : input -> (mode, refusal * refusal list) result
val mode_to_string : mode -> string
val refusal_to_string : refusal -> string

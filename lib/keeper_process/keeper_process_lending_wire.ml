(* What a Keeper process borrows of the server, and what both tell each other of
   accounts and candidates. Carried in {!Keeper_process_wire}; its digest covers
   this file. *)

(** Named by the Keeper process before it asks, and the same on every send. *)
type lease_id = string [@@deriving yojson]

type admission_class =
  | Priority
  | Standard
  | Background
[@@deriving yojson]

type pool =
  | Endpoint of
      { kind : string
      ; base_url : string
      ; credential : string option
            (** A name two processes give the same credential. It is not made
                from the credential in a way that could be read back. *)
      }
  | Account of
      { id : string
      ; kind : string
      ; base_url : string
      }
[@@deriving yojson]

type person_turn =
  { owner : string
  ; keeper_id : string
  ; channel : string
  ; stored_scope : Yojson.Safe.t
  ; token_scope : token_scope option  (** [None] for a turn without a token. *)
  ; runtime_id : string
  }

and token_scope =
  { scope : Yojson.Safe.t
  ; expires_at : float option
  }
[@@deriving yojson]

(** What the call of an account is for. The server judges it on the
    authorization log, which this process does not open. *)
type account_turn =
  | Operator_turn of { runtime_id : string option }
  | Person_turn of person_turn
  | Guest_turn of
      { owner : string
      ; keeper_id : string
      ; runtime_id : string
      }
[@@deriving yojson]

type resource =
  | Provider_permit of
      { pool : pool
      ; max : int
      ; priority_run_limit : int option
      }
  | Official_client_seat of { provider_id : string }
  | Account_call of
      { provider_account_id : string
      ; turn : account_turn
      }
[@@deriving yojson]

type patience =
  | In_line of admission_class
  | Only_if_free
[@@deriving yojson]

type held =
  { lease : lease_id
  ; resource : resource
  }
[@@deriving yojson]

type wanted =
  { lease : lease_id
  ; resource : resource
  ; patience : patience
  }
[@@deriving yojson]

type key_kind =
  | Login of { integration_id : string }
  | Key of
      { integration_id : string
      ; generation : int
      }
[@@deriving yojson]

(** What the log gives the turn of the account it calls. *)
type grant =
  { provider_account_id : string
  ; runtime_root : string
  ; kind : key_kind
  }
[@@deriving yojson]

type refusal =
  | Account_refused of string
  | Allowances_conflict of string
[@@deriving yojson]

type scope =
  | Provider_row of string
  | Credential_env of string
  | Credential_file of string
  | Official_client_home of
      { client : string
      ; home : string
      }
  | Person_api_key of string
[@@deriving yojson]

type quota_cause =
  | Payment_refused
  | Provider_quota_refused
  | Usage_read
[@@deriving yojson]

type observed =
  { cause : quota_cause
  ; noted_at : float
  ; rests_until : float
  }
[@@deriving yojson]

type quota_note =
  | Spent_until of
      { resets_at : float
      ; cause : quota_cause
      }
  | Spent of observed
  | Room_left of float
  | Succeeded of float
  | Payment_answered of observed
  | Small_request_answered of float
[@@deriving yojson]

type credential_refusal =
  | Credential_rejected
  | Refused_without_reason
  | Every_request_refused
[@@deriving yojson]

type refused =
  { refusal : credential_refusal
  ; at : float
  }
[@@deriving yojson]

type credential_note =
  | Refused of refused
  | Answered of float
  | Probe_answered of refused
  | Probe_refused of
      { observed : refused
      ; at : float
      }
[@@deriving yojson]

type attempt_failure =
  | Server_error
  | Provider_capacity
  | Network_transient
  | Provider_timeout
[@@deriving yojson]

type candidate_note =
  | Rate_limited of
      { noted_at : float
      ; retry_after : float option
      }
  | Attempt_failed of
      { noted_at : float
      ; failure : attempt_failure
      ; recorded_by : string
      }
  | Attempt_answered of
      { started_at : float option
      ; at : float
      }
[@@deriving yojson]

type note =
  | Quota of
      { scope : scope
      ; note : quota_note
      }
  | Credential of
      { scope : scope
      ; note : credential_note
      }
  | Candidate of
      { runtime_id : string
      ; note : candidate_note
      }
[@@deriving yojson]

(** Part of each hello. The server frees whatever it lent this process that is
    in neither list. *)
type declaration =
  { held : held list
  ; wanted : wanted list  (** In the order they were asked. *)
  ; notes : note list
  }
[@@deriving yojson]

type to_server =
  | Wanted of wanted
  | Given_back of { lease : lease_id }
      (** Also ends a request that is still in line. *)
  | Noted of note
[@@deriving yojson]

type to_keeper =
  | Queued of { lease : lease_id }
  | Lent of
      { lease : lease_id
      ; grant : grant option  (** With the call of a person's account. *)
      }
  | Busy of { lease : lease_id }
  | Refused of
      { lease : lease_id
      ; refusal : refusal
      }
  | Told of note list
[@@deriving yojson]

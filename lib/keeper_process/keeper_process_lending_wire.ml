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
  | Provider_permit of { pool : pool }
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
  | Not_counted of string
      (** The server could not lend this one, and says why. *)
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

type quota_rest =
  | Until of
      { resets_at : float
      ; cause : quota_cause
      }
  | Observed of observed
[@@deriving yojson]

type quota_held =
  { entry : quota_rest option
  ; paid : observed option
  ; refused_call : observed option
  ; spent_read : observed option
  ; answered_at : float option
  ; settled_at : float option
  ; room_at : float option
  }
[@@deriving yojson]

type for_person =
  | Rejected_credential
  | Refused_smallest_request
[@@deriving yojson]

type credential_held =
  { last : refused option
  ; for_person : (for_person * float) option
  ; answered_at : float option
  ; settled_at : float option
  }
[@@deriving yojson]

type rate_limited =
  { noted_at : float
  ; retry_after : float option
  }
[@@deriving yojson]

type attempt_failed =
  { noted_at : float
  ; failure : attempt_failure
  ; recorded_by : string
  }
[@@deriving yojson]

type answered =
  { started_at : float option
  ; at : float
  }
[@@deriving yojson]

type provider_wait =
  { noted_at : float
  ; seconds : float
  }
[@@deriving yojson]

type candidate_held =
  { rate_limit : rate_limited option
  ; failed_attempt : attempt_failed option
  ; waits : provider_wait list
  ; cleared_before : float option
  ; answered : answered option
  }
[@@deriving yojson]

(** All that one process holds of one subject. *)
type standing =
  | Of_account of
      { scope : scope
      ; quota : quota_held
      ; credential : credential_held
      }
  | Of_runtime of
      { runtime_id : string
      ; candidate : candidate_held
      }
[@@deriving yojson]

(** Part of each hello. The server frees whatever it lent this process that is
    in neither list. *)
type declaration =
  { held : held list
  ; wanted : wanted list  (** In the order they were asked. *)
  ; standings : standing list
  }
[@@deriving yojson]

type to_server =
  | Wanted of wanted
  | Given_back of { lease : lease_id }
      (** Also ends a request that is still in line. *)
  | Noted of note
  | Heard
      (** It took the last {!to_keeper.Told}. The server says no more of
          standings before that. *)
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
  | Recalled of
      { lease : lease_id
      ; refusal : string
      }
      (** The call of an account that was lent has to end: the turn lost the
          account. It stays counted until it is given back. *)
  | Known_here of standing list
      (** First on each connection: what the server knows. The process may know
          more, so it takes this beside what it holds. *)
  | Told of standing list  (** Replaces what the process holds of these. *)
[@@deriving yojson]

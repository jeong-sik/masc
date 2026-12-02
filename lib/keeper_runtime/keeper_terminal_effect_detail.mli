(** What failed when a terminal tool effect failed.

    The active cases name their producer's failure. Leaf strings are messages
    for people (a tool's own message, agent-core's detail); no code reads them
    to decide anything.

    A tool is named in the namespace its producer holds.
    [internal_tool_name] is the keeper descriptor's internal name, the one
    dispatch and telemetry use. [model_tool_name] is the name the model called.

    The module lives in [masc.keeper_runtime] because the failure crosses
    [masc.runtime] (official-client transports) and [Keeper_internal_error],
    both of which sit below the keeper library that produces it. *)

(** Why the recovery proposal tool refused a proposal. *)
type recovery_rejection =
  | Recovery_store_failed
  | Recovery_source_unavailable
  | Recovery_submission_invalid
  | Recovery_projection_rejected

(** A composition failure previously recorded in a receipt or deferred lane.
    Only the wire decoder can construct its contents. *)
type recorded_composition

type t =
  | Recorded_composition of recorded_composition
  | Tool_failed of
      { internal_tool_name : string
      ; message : string
      }
  | Terminal_tool_receipt_missing of { internal_tool_name : string }
  | Output_artifact_unstored of { message : string }
  | Output_over_inline_budget of { message : string }
  | Result_delivery_failed of
      { model_tool_name : string
      ; message : string
      }
  | Tool_result_retention_failed of
      { model_tool_name : string
      ; message : string
      }
      (** The returned original could not be durably retained at a host stop.
          This detail alone makes no assertion about effect commitment. *)
  | Boundary_observation_failed of
      { model_tool_name : string
      ; cause : Keeper_request_failure_core.t
            (** The observation returned an agent-core error; it is kept as the
                typed projection, not as its rendered text. *)
      }
  | Recovery_proposal_rejected of
      { model_tool_name : string
      ; rejection : recovery_rejection
      ; message : string
      }
  | Agent_core_terminal_effect of { detail : string }
      (** Agent-core's [TerminalTool{Effect,Durability}Failed.detail]; agent-core
          owns that text. *)

val summary : t -> string
(** One line for people: line breaks inside leaf messages become spaces.
    Computed from the value, never stored. *)

val to_yojson : t -> Yojson.Safe.t
(** A JSON object tagged by ["kind"]. *)

val of_yojson : Yojson.Safe.t -> (t, string) result
(** Strict: an unknown [kind], a missing or extra field, or a field of the
    wrong shape is [Error]. Nothing is filled with a default. *)

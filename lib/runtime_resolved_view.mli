(** The runtime state the Runtime screen reads, as typed values: each
    runtime's credential, admission and standing, the lanes dispatch can walk
    and the media overrides. [Query.runtimeResolved] renders this view. The
    REST document [/api/v1/runtime/resolved] is built beside it from the same
    [Runtime_credential_state], [Runtime_admission], [Runtime_dispatch_lanes]
    and {!standing_of_runtime}, so the two answer one state the same way. *)

type transport =
  | Http
  | Cli
[@@deriving enumerate]

type runtime =
  { runtime_id : string
  ; provider : string
  ; provider_id : string
  ; model : string
  ; declared_reasoning_effort : string option
  ; transport : transport
  ; is_local : bool
  ; credential_state : Runtime_credential_state.t
  ; supports_image_input : bool
  ; supports_image_output : bool
  ; standing : Runtime_standing.standing
  ; admission : Runtime_admission.t option
  }

type lane =
  { lane_id : string
  ; runtime_ids : string list
  ; origin : Runtime_dispatch_lanes.origin
  }

type t =
  { config_path : string option
  ; default_route : string option
  ; default_runtime : runtime option
  ; runtimes : runtime list
  ; lanes : lane list
  ; media : Runtime_schema.media_overrides
  }

val standing_of_runtime
  :  now:float
  -> Runtime_instance.t
  -> Runtime_standing.standing * Runtime_candidate_backpressure.answered option
(** The runtime's standing and last answer, from one read of its cell, with the
    credential state and the Keeper walk's rate-limit rest the proof takes. *)

val load : now:float -> config:Workspace.config -> t
(** One read of the loaded runtime state. *)

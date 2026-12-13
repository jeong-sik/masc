(** Observations of a local Rocq verification run. No subprocesses,
    network access, or source modifications. File reads and hashing
    belong in an I/O worker. *)
type suite = Rocq_registry.suite

type problem =
  | No_registry
  | Invalid_registry
  | Unreadable_source
  | Invalid_report
  | Inventory_changed
  | Inputs_changed

type run = private
  { verified_at : string
  ; coqc : string
  ; ocaml : string
  ; inputs_sha256 : string
  ; results : (suite * int) list
  }

type t = private
  | Unavailable of problem
  | Not_run of suite list
  | Stale of suite list * problem
  | Verified of run

val problem_code : problem -> string

val read : root:string -> report:string -> now:float -> t
(** A missing report exposes only the registered suites. Only a
    structurally complete report matching the current manifest can
    return counts of closed declarations. The publication path must
    yield identical bytes before and after checking source inputs.
    The operator controls both inputs.
    Relative paths resolve from the process working directory. This
    comparison does not attest to the installed executable. *)

module For_testing : sig
  val read :
    after_hash:(unit -> unit) -> root:string -> report:string -> now:float -> t
  (** Place a file replacement between input verification and the final
      observation of the published report, without global hooks. *)
end

val source_root : unit -> string
val report_path : root:string -> string
val snapshot_at : now:float -> t
(** Compare the report against the time assigned to the authorized read. *)

val snapshot : unit -> t
(** [MASC_LAUNCH_SOURCE_ROOT] defaults to the process working directory.
    Read [artifacts/rocq/verified.json] under that source root. *)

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
  ; prover : string
  ; ocaml : string
  ; inputs_sha256 : Agent_core_sha256.t
  ; results : (suite * int) list
  }

type t = private
  | Unavailable of problem
  | Not_run of suite list
  | Stale of suite list * problem
  | Verified of run

val problem_code : problem -> string

type scan

val scan : root:string -> report:string -> now:float -> scan
(** Parse and align the registered suites before hashing any input.
    Results are opaque until the same publication is confirmed. *)

val finish : scan -> t
(** Re-read the report on both sides of the final input inventory
    and metadata check. A replacement or a missing input can require
    a fresh read. No multi-file transaction is assumed. *)

val read : root:string -> report:string -> now:float -> t
(** Run [scan] and [finish] in order. A missing report exposes only
    the registered suites. Only a complete report matching the manifest
    can return counts of closed declarations. The operator controls
    both inputs. Relative paths resolve from the process working directory.
    This comparison does not attest to the installed executable. *)

val source_root : unit -> string
val report_path : root:string -> string
val snapshot_at : now:float -> t
(** Compare the report against the time assigned to the authorized read. *)

val snapshot : unit -> t
(** [MASC_LAUNCH_SOURCE_ROOT] defaults to the process working directory.
    Read [artifacts/rocq/verified.json] under that source root. *)

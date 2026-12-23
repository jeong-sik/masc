(** Structured Logging — level-based structured log system.

    Provides typed log records with key-value fields, composable sinks,
    and zero-cost filtering for disabled levels.

    Design:
    - [sink] is [record -> unit] — composable and lightweight.
    - [field] is a closed variant for schema enforcement at call sites.
    - [J] acts as an escape hatch for arbitrary JSON payloads.
    - Disabled levels skip record allocation entirely. *)

(* ── Level ────────────────────────────────────────────────────── *)

type level =
  | Debug
  | Info
  | Warn
  | Error

let level_to_int = function
  | Debug -> 0
  | Info -> 1
  | Warn -> 2
  | Error -> 3
;;

let level_to_string = function
  | Debug -> "debug"
  | Info -> "info"
  | Warn -> "warn"
  | Error -> "error"
;;

(* ── Field ────────────────────────────────────────────────────── *)

type field =
  | S of string * string
  | I of string * int
  | F of string * float
  | B of string * bool
  | J of string * Yojson.Safe.t
  | Secret of string * Llm_provider.Secret.t

let field_to_json = function
  | S (k, v) -> k, `String v
  | I (k, v) -> k, `Int v
  | F (k, v) -> k, `Float v
  | B (k, v) -> k, `Bool v
  | J (k, v) -> k, v
  | Secret (k, _) -> k, `String "<redacted>"
;;

(* ── Record ───────────────────────────────────────────────────── *)

type record =
  { ts : float
  ; level : level
  ; module_name : string
  ; message : string
  ; fields : field list
  }

(* ── Sink ─────────────────────────────────────────────────────── *)

type sink = record -> unit

(* ── Global state ─────────────────────────────────────────────── *)

(* Global logger configuration is shared across domains.
   Atomic.t keeps reads lock-free. [add_sink] linearizes through a CAS
   loop and [clear_sinks] through an atomic store. When they race, the final
   sink set reflects whichever operation linearizes last. *)
let global_level = Atomic.make Info
let global_sinks : sink list Atomic.t = Atomic.make []

let rec atomic_update atom ~f =
  let current = Atomic.get atom in
  let next = f current in
  if not (Atomic.compare_and_set atom current next) then atomic_update atom ~f
;;

let set_global_level level = Atomic.set global_level level
let add_sink sink = atomic_update global_sinks ~f:(fun sinks -> sink :: sinks)

let clear_sinks () = Atomic.set global_sinks []

(* ── Logger instance ──────────────────────────────────────────── *)

type t = { module_name : string }

let create ~module_name () = { module_name }

(* ── Core emit ────────────────────────────────────────────────── *)

let emit t level message fields =
  (* Zero-cost: skip record allocation if level is below threshold *)
  if level_to_int level >= level_to_int (Atomic.get global_level)
  then (
    match Atomic.get global_sinks with
    | [] -> ()
    | sinks ->
      let record =
        { ts = Unix.gettimeofday ()
        ; level
        ; module_name = t.module_name
        ; message
        ; fields
        }
      in
      List.iter (fun sink -> sink record) sinks)
;;

let debug t message fields = emit t Debug message fields
let info t message fields = emit t Info message fields
let warn t message fields = emit t Warn message fields
let error t message fields = emit t Error message fields

(* ── Collector sink (for testing) ─────────────────────────────── *)

let collector_sink () : sink * (unit -> record list) =
  let records = Atomic.make [] in
  let sink record = atomic_update records ~f:(fun rs -> record :: rs) in
  let get () = List.rev (Atomic.get records) in
  sink, get
;;

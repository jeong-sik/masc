(** Read-only native observation of the checkout used by Dashboard_rocq. *)
type error = Native of Native_file_change.error | Filesystem of Unix.error
type state = Starting | Available | Unavailable of error | Stopped

val health_json : unit -> Yojson.Safe.t
(** Atomic coverage status without source paths or proof verdicts. *)

val start :
  sw:Eio.Switch.t -> mono_clock:_ Eio.Time.Mono.t ->
  report:(state -> unit) -> unit
(** Watch registry and report paths, including creation and replacement.
    While both files exist, observe the same two source trees and verifier
    inputs as the reader. Invalidate [Verification_rocq] only. Never run a
    proof, follow a link within the checkout or read a proof's contents.
    Only the newest worker may publish coverage. A new start retires its
    predecessor, which closes its own native handles after its wait ends.
    Closing an older switch leaves the newest coverage untouched. *)

(* Why the server tunes at all. A minor collection is a stop-the-world
   barrier across every domain, so a domain collecting eight times as often
   stops the whole process eight times as often. Measured on this machine
   with fourteen allocating domains: p99 of a quiet domain's work was 169 us
   with four of them and 11 ms with fourteen.

   Measured 2026-09-05: a domain spawned after a 4M-word set reports the
   runtime's initial size, so a single set in [main_eio.ml] reached one
   domain out of fifteen and the live server ran its pool on the default.
   Each domain therefore applies its heap on its own first step. [Gc.get] is
   a read of the domain's own state, not a barrier. *)
type t =
  | Runtime_default
  | Tuned
  | Server

let tuned_words = 4 * 1024 * 1024

(* Measured 2026-12-25 on the live server with [tuned_words]: 112 collections
   a minute, 92 of them because one domain had filled its heap. A stop held
   the main domain for 49 ms on average, about 4 ms of it its own collection
   and the rest waiting for the other domains. Replaying that window's
   allocation against a heap four times as large leaves 17 of the 92. *)
let server_words = 16 * 1024 * 1024

let grow_to words =
  match Sys.getenv_opt "OCAMLRUNPARAM" with
  | Some _ -> ()
  | None ->
    let control = Gc.get () in
    if control.Gc.minor_heap_size < words
    then Gc.set { control with Gc.minor_heap_size = words }
;;

let apply = function
  | Runtime_default -> ()
  | Tuned -> grow_to tuned_words
  | Server -> grow_to server_words
;;

let domain_mgr policy (mgr : _ Eio.Domain_manager.t) =
  match mgr with
  | Eio.Resource.T (inner, ops) ->
    let module Inner = (val Eio.Resource.get ops Eio.Domain_manager.Pi.Mgr) in
    let module Applying = struct
      type t = Inner.t

      let run t fn =
        Inner.run t (fun ~cancelled ->
          apply policy;
          fn ~cancelled)
      ;;

      let run_raw t fn =
        Inner.run_raw t (fun () ->
          apply policy;
          fn ())
      ;;
    end
    in
    (Eio.Resource.T (inner, Eio.Domain_manager.Pi.mgr (module Applying))
      : Eio.Domain_manager.ty Eio.Resource.t)
;;

(* Each line below that names Eio_unix is refused, except the two marked
   lines, which use a name an earlier line already refused. *)
let direct f = Eio_unix.run_in_systhread f
let labelled f = Eio_unix.run_in_systhread ~label:"x" f
let as_value fs = List.map Eio_unix.run_in_systhread fs
module Alias = Eio_unix
let through_alias f = Alias.run_in_systhread f (* the alias line is refused *)
open Eio_unix
let local_open f = Eio_unix.(run_in_systhread f)
let let_module f = let module M = Eio_unix in M.run_in_systhread f
include Eio_unix
let pool f = Eio_unix.Private.Thread_pool.run_in_systhread f
module Private_alias = Eio_unix.Private
let pool_unit f = Eio_unix__Thread_pool.run_in_systhread f
let performed f = Effect.perform (Eio_unix.Private.Thread_pool.Run_in_systhread f)
module Functor (X : sig end) = struct end
module Applied = Functor (Eio_unix)
let first_class = (module Eio_unix : S)
let dune_alias f = Eio_unix__.Thread_pool.run_in_systhread f
module Dune_alias_private = Eio_unix__.Private
let through_dune_alias f = Dune_alias_private.Thread_pool.run_in_systhread f (* refused above *)

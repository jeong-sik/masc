(** See .mli for the contract. *)

type memory = int
type cpus = int

let memory_of_string = Keeper_guest_quantity.mebibytes_of_string

let memory_mib memory = memory
let memory_argv memory = Printf.sprintf "%dm" memory

let cpus_form = "a whole number of 1 or more, e.g. 4"

let cpus_of_int count =
  if count > 0
  then Ok count
  else Error (Printf.sprintf "%d is not a guest CPU count; expected %s" count cpus_form)
;;

(* Quotes the text as written, so "0" and " 4" are refused as themselves. *)
let cpus_of_string raw =
  match Keeper_guest_quantity.decimal_digits raw with
  | Some count when count > 0 -> Ok count
  | Some _ | None ->
    Error (Printf.sprintf "%S is not a guest CPU count; expected %s" raw cpus_form)
;;

let cpus_count cpus = cpus

type t =
  { memory : memory
  ; cpus : cpus
  }

let equal a b = Int.equal a.memory b.memory && Int.equal a.cpus b.cpus

let to_string size =
  Printf.sprintf "memory=%s cpus=%d" (memory_argv size.memory) size.cpus
;;

let resolve ~memory ~cpus ~default_memory ~default_cpus =
  let memory =
    match memory with
    | Some own -> Ok own
    | None -> default_memory ()
  in
  let cpus =
    match cpus with
    | Some own -> Ok own
    | None -> default_cpus ()
  in
  match memory, cpus with
  | Ok memory, Ok cpus -> Ok { memory; cpus }
  | Error detail, Ok _ | Ok _, Error detail -> Error detail
  | Error memory_detail, Error cpus_detail -> Error (memory_detail ^ "; " ^ cpus_detail)
;;

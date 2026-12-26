type lease_lock =
  { boot : string
  ; device : int
  ; inode : int
  }

type t =
  { process : string
  ; lease : lease_lock
  }

(* Written by [begin_] and [end_under], whose production callers hold one
   mutex ([Server_startup_takeover]), and read on every domain. *)
let tenure : t option Atomic.t = Atomic.make None

let begin_ begun = Atomic.set tenure (Some begun)
let current () = Atomic.get tenure

let end_under ~device ~inode =
  match current () with
  | Some { lease; process = _ }
    when Int.equal lease.device device && Int.equal lease.inode inode ->
    Atomic.set tenure None
  | Some _ | None -> ()

let same_lock a b =
  String.equal a.boot b.boot
  && Int.equal a.device b.device
  && Int.equal a.inode b.inode

let writer_has_ended writer =
  match current (), writer with
  | Some mine, Some theirs ->
    same_lock mine.lease theirs.lease && not (String.equal mine.process theirs.process)
  | Some _, None | None, Some _ | None, None -> false

let process_field = "process"
let boot_field = "kernel_boot"
let device_field = "lease_device"
let inode_field = "lease_inode"

let to_json { process; lease = { boot; device; inode } } =
  `Assoc
    [ process_field, `String process
    ; boot_field, `String boot
    ; device_field, `Int device
    ; inode_field, `Int inode
    ]

let of_json = function
  | `Assoc fields ->
    (match
       ( String_assoc.unique process_field fields
       , String_assoc.unique boot_field fields
       , String_assoc.unique device_field fields
       , String_assoc.unique inode_field fields )
     with
     | Some (`String process), Some (`String boot), Some (`Int device), Some (`Int inode) ->
       Some { process; lease = { boot; device; inode } }
     | _ -> None)
  | _ -> None

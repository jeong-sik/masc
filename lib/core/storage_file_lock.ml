type mode = Shared | Exclusive

external apply :
  Unix.file_descr -> write:bool -> wait:bool -> release:bool -> unit
  = "masc_storage_record_lock"

let lock fd mode = apply fd ~write:(mode = Exclusive) ~wait:true ~release:false

let try_lock fd mode =
  match apply fd ~write:(mode = Exclusive) ~wait:false ~release:false with
  | () -> true
  | exception Unix.Unix_error ((Unix.EACCES | Unix.EAGAIN), _, _) -> false

let unlock fd = apply fd ~write:false ~wait:false ~release:true

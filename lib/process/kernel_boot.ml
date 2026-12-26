(* [None] on every platform but Darwin. *)
external darwin_boot_session : unit -> string option = "masc_darwin_boot_session"

let linux_boot_id () =
  match In_channel.with_open_bin "/proc/sys/kernel/random/boot_id" In_channel.input_all with
  | exception Sys_error _ -> None
  | text ->
    (match String.trim text with
     | "" -> None
     | id -> Some id)

let id () =
  match darwin_boot_session () with
  | Some _ as id -> id
  | None -> linux_boot_id ()

type io = { run : 'a. (unit -> 'a) -> 'a }
let inline = { run = (fun f -> f ()) }
type t = { fd : Unix.file_descr; mutable active : bool; io : io; path : string }

module Descriptor = Directory_descriptor

external remove_regular : Unix.file_descr -> string -> float option -> bool
  = "caml_masc_retention_remove_regular"
external unlink_entry_at : Unix.file_descr -> string -> bool
  = "caml_masc_retention_unlink_entry"
external remove_empty_checked : Unix.file_descr -> string -> bool
  = "caml_masc_retention_remove_empty_checked"
external remove_empty : Unix.file_descr -> string -> unit
  = "caml_masc_retention_remove_empty"

let descriptor directory =
  if not directory.active then invalid_arg "expired retention directory";
  directory.fd

let leaf name =
  if name = "" || name = "." || name = ".."
     || String.contains name '/' || String.contains name '\000'
  then invalid_arg "retention directory requires one child name"

let scope io path fd f =
  let directory = { fd; active = true; io; path } in
  let close () = directory.active <- false; Unix.close fd in
  match f directory with
  | result -> close (); result
  | exception exn ->
    let bt = Printexc.get_raw_backtrace () in
    (* A release error must not erase callback cancellation. A normal-return
       close error stays an original I/O exception for the owning observer. *)
    (try close () with
     | (Sys_error _ | Unix.Unix_error _) as cleanup ->
       (try Printf.eprintf
              "[retention] close(%S) after %s failed: %s\n%!"
              path (Printexc.to_string exn) (Printexc.to_string cleanup)
        with Sys_error _ | Unix.Unix_error _ -> ()));
    Printexc.raise_with_backtrace exn bt

let with_child directory name f =
  leaf name;
  match directory.io.run (fun () -> Descriptor.open_child (descriptor directory) name) with
  | fd -> Some (scope directory.io (Filename.concat directory.path name) fd f)
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR | Unix.ELOOP), _, _) -> None

let with_root ?(io = inline) path f =
  if Filename.is_relative path || String.contains path '\000'
  then invalid_arg "retention root requires an absolute physical path";
  let components = String.split_on_char '/' path |> List.filter (fun s -> s <> "") in
  List.iter leaf components;
  let rec walk directory = function
    | [] -> Some (f directory)
    | name :: rest ->
      (match directory.io.run (fun () -> Descriptor.open_child (descriptor directory) name) with
       | fd -> scope directory.io (Filename.concat directory.path name) fd
           (fun child -> walk child rest)
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None)
  in
  scope io "/" (io.run (fun () -> Descriptor.open_root "/"))
    (fun directory -> walk directory components)

let names directory =
  directory.io.run (fun () -> Descriptor.names (descriptor directory))
  |> List.filter (fun name -> name <> "." && name <> "..")

let fold_children directory ~init ~f =
  List.fold_left (fun acc name ->
    match with_child directory name (f acc name) with
    | None -> acc
    | Some result -> result) init (names directory)

let rec descend directory components f =
  match components with
  | [] -> f directory
  | name :: rest ->
    (match with_child directory name (fun child -> descend child rest f) with
     | None -> 0
     | Some result -> result)

(* Cap each [io.run] batch so large flat directories (tens of thousands of
   files) amortize cross-domain systhread dispatch without monopolizing a
   worker thread or delaying cancellation checks between chunks. *)
let batch_size = 256

let rec take_chunk n acc xs =
  if n <= 0
  then List.rev acc, xs
  else
    match xs with
    | [] -> List.rev acc, []
    | x :: rest -> take_chunk (n - 1) (x :: acc) rest

let log_remove_regular_error directory operation name error =
  (* A rejected leaf stays for the next pass. Its failure must not prevent
     unrelated stores from applying their own retention policy. This path
     is a diagnostic label only; authority remains the held descriptor. *)
  let diagnostic_path =
    if name = "" then directory.path else Filename.concat directory.path name
  in
  try
    Stdlib.Printf.eprintf "[retention] %s(%S): %s; keeping entry for next pass\n%!"
      operation diagnostic_path (Unix.error_message error)
  with Sys_error _ | Unix.Unix_error _ -> ()

let remove_regular_file ?older_than directory name =
  leaf name;
  match directory.io.run (fun () -> remove_regular (descriptor directory) name older_than) with
  | removed -> removed
  | exception Unix.Unix_error (error, operation, _) ->
    log_remove_regular_error directory operation name error;
    false

let remove_regular_files ?older_than directory names =
  List.iter leaf names;
  ignore (descriptor directory : Unix.file_descr);
  let rec loop total = function
    | [] -> total
    | remaining ->
      let chunk, rest = take_chunk batch_size [] remaining in
      let removed, warnings =
        match
          directory.io.run (fun () ->
            let fd = descriptor directory in
            let rec run_chunk count warnings = function
              | [] -> count, List.rev warnings
              | name :: tail ->
                (match remove_regular fd name older_than with
                 | true -> run_chunk (count + 1) warnings tail
                 | false -> run_chunk count warnings tail
                 | exception Unix.Unix_error (error, operation, _) ->
                   run_chunk count ((operation, name, error) :: warnings) tail)
            in
            run_chunk 0 [] chunk)
        with
        | result -> result
        | exception Unix.Unix_error (error, operation, param) ->
          0, [ (operation, param, error) ]
      in
      List.iter
        (fun (operation, name, error) ->
           log_remove_regular_error directory operation name error)
        warnings;
      loop (total + removed) rest
  in
  loop 0 names

external open_entry : Unix.file_descr -> string -> Unix.file_descr
  = "caml_masc_owned_entry_open"

external rename_noreplace : Unix.file_descr -> string -> Unix.file_descr -> string -> unit
  = "caml_masc_rename_noreplace_at"

let remove_if_unchanged directory name ~capture:staged ~owner_uid ~device ~inode ~expected =
  leaf name;
  leaf staged;
  if String.equal name staged then invalid_arg "capture must differ from the source";
  let matches (stat : Unix.stats) =
    stat.st_kind = Unix.S_REG && stat.st_nlink = 1 && stat.st_uid = owner_uid
    && stat.st_dev = device && stat.st_ino = inode
    && stat.st_size = String.length expected
  in
  directory.io.run (fun () ->
    let dir = descriptor directory in
    let inspect leaf f =
      match open_entry dir leaf with
      | exception Unix.Unix_error ((Unix.ENOENT | Unix.EINVAL | Unix.ELOOP), _, _) -> false
      | fd -> Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
          matches (Unix.fstat fd) && f fd)
    in
    (* Avoid moving a known replacement. This check alone is insufficient:
       compare the object at the private name after claiming it as well. *)
    inspect name (fun _ ->
      match rename_noreplace dir name dir staged with
      | exception Unix.Unix_error ((Unix.ENOENT | Unix.EEXIST), _, _) -> false
      | () ->
          let restore () = rename_noreplace dir staged dir name in
          match
            inspect staged (fun fd ->
              match Fd_read_exact.read fd ~length:(String.length expected) with
              | Some current -> String.equal expected current && matches (Unix.fstat fd)
              | None -> false)
            && unlink_entry_at dir staged
          with
          | true -> true
          | false -> restore (); false
          | exception exn ->
              let bt = Printexc.get_raw_backtrace () in
              restore ();
              Printexc.raise_with_backtrace exn bt))

let unlink_entry directory name =
  leaf name;
  directory.io.run (fun () -> unlink_entry_at (descriptor directory) name)

let remove_empty_child_checked directory name =
  leaf name;
  directory.io.run (fun () -> remove_empty_checked (descriptor directory) name)

let remove_empty_child directory name =
  leaf name;
  directory.io.run (fun () -> remove_empty (descriptor directory) name)

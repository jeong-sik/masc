module Key = Backend_file_key

type path = Eio.Fs.dir_ty Eio.Path.t
type lookup = Visible | Legacy_sidecar | Reserved | Absent

let visibility : Key.role -> lookup = function
  | Payload | Lease -> Visible
  | Sidecar -> Legacy_sidecar
  | Staging | Fence -> Reserved

let named ~root ~key path =
  let logical = visibility (Key.classify key) in
  if logical = Reserved || not (Key.directory_sensitive key) then logical
  else
    match Eio.Path.native root, Eio.Path.native path with
    | Some root, Some name ->
        Systhread_host.run ~label:"backend-entry-role" (fun () ->
          let parent = Unix.realpath (Filename.dirname name) in
          let canonical = Filename.concat parent (Filename.basename name) in
          visibility (Key.classify_native ~root canonical))
    | _ -> logical

let may_write ~root ~key path =
  not (Key.directory_sensitive key) || named ~root ~key path = Visible

let linked ~root path =
  match Eio.Path.native root, Eio.Path.native path with
  | Some root, Some name ->
      Systhread_host.run ~label:"backend-link-role" (fun () ->
        match Unix.realpath name with
        | exception Unix.Unix_error ((Unix.ENOENT | Unix.ELOOP), _, _) -> Absent
        | target ->
            match visibility (Key.classify_native ~root target) with
            | Visible -> Visible
            | Reserved | Legacy_sidecar -> Reserved
            | Absent -> Absent)
  | _ -> Reserved

let follow path =
  match Eio.Path.stat ~follow:true path with
  | stat -> Some stat
  | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> None
  | exception exn when System_error_class.errno_of_exn exn =
      Some (System_error_class.errno_of_unix_error Unix.ELOOP) -> None

let lookup ~root ~key path =
  match Eio.Path.kind ~follow:false path with
  | `Regular_file -> named ~root ~key path
  | `Symbolic_link ->
      if visibility (Key.classify key) <> Visible then Reserved
      else begin match follow path with
        | Some { kind = `Regular_file; _ } -> linked ~root path
        | _ -> Absent
      end
  | _ -> Absent

(* The final partial segment selects children of the scan root before
   inspecting each entry. No unrelated subtree needs a stat. *)
let scan_root root prefix =
  match String.rindex_opt prefix ':' with
  | None -> root, "", prefix
  | Some separator ->
      let parent = String.sub prefix 0 separator in
      let stem = String.sub prefix 0 (separator + 1) in
      let last = String.sub prefix (separator + 1) (String.length prefix - separator - 1) in
      Eio.Path.(root / Key.relative_path parent), stem, last

(* Only a directory link can introduce a cycle. Compare identities on that
   path alone. A sibling spelling of the same directory remains valid. *)
let ancestor ancestors (target : Eio.File.Stat.t) =
  List.exists (fun dir ->
    match follow dir with
    | Some stat -> stat.dev = target.dev && stat.ino = target.ino
    | None -> false) ancestors

let list ~root ~prefix =
  let rec collect ~ancestors ~stem ~last dir acc =
    match Directory_entries.read dir with
    | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> acc
    | entries ->
        let ancestors = dir :: ancestors in
        let descend acc name =
          collect ~ancestors ~stem:(stem ^ name ^ ":") ~last:"" Eio.Path.(dir / name) acc
        in
        let regular acc name =
          let key = stem ^ name in
          let visible =
            if Key.directory_sensitive key then named ~root ~key Eio.Path.(dir / name)
            else visibility (Key.classify key)
          in
          if visible = Visible then key :: acc else acc
        in
        let inspect acc name =
          let path = Eio.Path.(dir / name) in
          match Eio.Path.kind ~follow:false path with
          | `Regular_file -> regular acc name
          | `Directory -> descend acc name
          | `Symbolic_link ->
              (match follow path with
               | Some ({ kind = `Directory; _ } as stat) when not (ancestor ancestors stat) ->
                   descend acc name
               | Some { kind = `Regular_file; _ } ->
                   let key = stem ^ name in
                   if visibility (Key.classify key) = Visible && linked ~root path = Visible
                   then key :: acc else acc
               | _ -> acc)
          | _ -> acc
        in
        List.fold_left
          (fun acc (name, kind) ->
            if not (String.starts_with ~prefix:last name) then acc
            else match kind with
              | Directory_entries.Regular -> regular acc name
              | Directory -> descend acc name
              | Inspect -> inspect acc name)
          acc entries
  in
  let dir, stem, last = scan_root root prefix in
  match follow dir with
  | Some { kind = `Directory; _ } ->
      List.sort_uniq String.compare (collect ~ancestors:[] ~stem ~last dir [])
  | _ -> []

module Key = Backend_file_key

type path = Eio.Fs.dir_ty Eio.Path.t
type lookup = Visible | Legacy_sidecar | Reserved | Absent | Not_a_file

let visibility : Key.role -> lookup = function
  | Payload | Lease -> Visible
  | Sidecar -> Legacy_sidecar
  | Staging | Fence -> Reserved

let observe_parent root path =
  match Eio.Path.native root, Eio.Path.native path with
  | Some root, Some name ->
      Systhread_host.run ~label:"backend-entry-role" (fun () ->
        match Unix.realpath name with
        | resolved -> Some (Key.directory ~root resolved)
        | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None)
  | _ -> None

let member ~key ~name directory =
  let logical = visibility (Key.classify key) in
  if logical = Reserved then logical
  else match Lazy.force directory with
    | Some directory -> visibility (Key.entry directory name)
    | None -> logical

let named ~root ~key path =
  if not (Key.directory_sensitive key) then visibility (Key.classify key)
  else match Eio.Path.split path with
    | Some (parent, name) -> member ~key ~name (lazy (observe_parent root parent))
    | None -> Reserved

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
            | Absent -> Absent
            | Not_a_file -> Not_a_file)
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
        | Some _ -> Not_a_file
        | None -> Absent
      end
  | `Not_found -> Absent
  | `Unknown | `Fifo | `Character_special | `Directory | `Block_device | `Socket -> Not_a_file

(* Only a directory link can introduce a cycle. Compare identities on that
   path alone. A sibling spelling of the same directory remains valid. *)
let ancestor ancestors (target : Eio.File.Stat.t) =
  List.exists (fun dir ->
    match follow dir with
    | Some stat -> stat.dev = target.dev && stat.ino = target.ino
    | None -> false) ancestors

type traversal = Visible_keys | Lease_records

(* Prefix selection follows the same branch as a complete traversal.
   Visit only the specified ancestors. A link back to a skipped parent
   must not give a prefix a different set of keys than a full listing. *)
let scan_root ~traversal root prefix =
  let unusable () =
    match traversal with
    | Visible_keys -> None
    | Lease_records -> raise (Sys_error "backend lease root is not a readable directory")
  in
  let rec walk ancestors dir = function
    | [] -> None
    | [last] -> Some (ancestors, dir, last)
    | name :: rest ->
        let ancestors = dir :: ancestors in
        let child = Eio.Path.(dir / name) in
        match Eio.Path.kind ~follow:false child with
        | `Directory -> walk ancestors child rest
        | `Symbolic_link ->
            (match follow child with
             | Some ({ kind = `Directory; _ } as stat) when not (ancestor ancestors stat) ->
                 walk ancestors child rest
             | _ -> unusable ())
        | `Not_found -> None
        | _ -> unusable ()
  in
  walk [] root (String.split_on_char ':' prefix)

let list ~root ~prefix =
  let rec collect ~ancestors ~stem ~last dir acc =
    match Directory_entries.read dir with
    | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> acc
    | entries ->
        let ancestors = dir :: ancestors in
        let directory = lazy (observe_parent root dir) in
        let descend acc name =
          collect ~ancestors ~stem:(stem ^ name ^ ":") ~last:"" Eio.Path.(dir / name) acc
        in
        let regular acc name =
          let key = stem ^ name in
          let visible =
            if Key.directory_sensitive key then member ~key ~name directory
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
            if last <> "" && not (String.starts_with ~prefix:last name) then acc
            else match kind with
              | Directory_entries.Regular -> regular acc name
              | Directory -> descend acc name
              | Inspect -> inspect acc name)
          acc entries
  in
  match scan_root ~traversal:Visible_keys root prefix with
  | None -> []
  | Some (ancestors, dir, last) ->
      let stem = String.sub prefix 0 (String.length prefix - String.length last) in
      List.sort_uniq String.compare (collect ~ancestors ~stem ~last dir [])

let fold_leases ~root ~init ~native ~portable =
  match scan_root ~traversal:Lease_records root Key.lease_prefix with
  | None -> init
  | Some (_, dir, _) ->
      (* A valid logical alias may resolve to a physical group with a name
         that cannot itself be a key component. Walk each group directly,
         skipping the alias. The final name is always a logical component. *)
      let accept ~at_root name =
        Key.lease_entry ~at_root name = Lease && Option.is_none (Key.component_error name)
      in
      Directory_entries.fold_regular_files dir ~accept ~init ~native ~portable

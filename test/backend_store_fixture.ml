let with_store f =
  Eio_main.run @@ fun env ->
  let fs = Eio.Stdenv.fs env in
  Workspace_core.with_scratch_config ~fs @@ fun config ->
  match config.backend with
  | Workspace_core.FileSystem backend -> f ~fs ~config backend
  | Workspace_core.Memory _ -> Alcotest.fail "expected a file-backed store"

let with_eio_env f = with_store (fun ~fs:_ ~config:_ backend -> f backend)

let require = function
  | Ok value -> value
  | Error error -> Alcotest.fail (Backend.show_error error)

let observe_fs ?(on_read=ignore) ?(input=Fun.id) ?(opened=ignore) ?(writing=ignore)
    ?(opening_dir=ignore) ?(publishing=ignore) ?(stating=ignore) ?(unlinking=ignore) fs : Eio.Fs.dir_ty Eio.Path.t =
  let rec observe : 'a. ([> Eio.Fs.dir_ty ] as 'a) Eio.Resource.t -> 'a Eio.Resource.t =
    fun (Eio.Resource.T (dir, ops)) ->
      let module Dir = (val Eio.Resource.get ops Eio.Fs.Pi.Dir) in
      let module Observed = struct
        include Dir
        let open_dir dir ~sw path =
          opening_dir path;
          observe (Dir.open_dir dir ~sw path)
        let rename dir old_path new_dir new_path =
          publishing new_path;
          Dir.rename dir old_path new_dir new_path
        let unlink dir path =
          unlinking path;
          Dir.unlink dir path
        let open_out dir ~sw ~append ~create path =
          let flow = Dir.open_out dir ~sw ~append ~create path in
          writing path;
          flow
        let open_in dir ~sw path =
          let flow = Dir.open_in dir ~sw (input path) in
          opened path;
          flow
        let stat dir ~follow path =
          stating path;
          Dir.stat dir ~follow path
        let read_dir dir path =
          on_read path;
          Dir.read_dir dir path
      end in
      Eio.Resource.T (dir, Eio.Resource.handler
        (Eio.Resource.H (Eio.Fs.Pi.Dir, (module Observed)) :: Eio.Resource.bindings ops))
  in
  let dir, prefix = fs in
  observe dir, prefix

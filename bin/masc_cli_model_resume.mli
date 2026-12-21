(** Apply saved model settings to the authenticated owner of this workspace.
    No provider inference, guest boot, or token rotation is performed. With
    [expected_config_directory], the server must confirm it reads that config
    root, the one setup verified the model in; otherwise nothing resumes. *)
val run :
  expected_config_directory:string option -> base_path:string -> port:int -> int
